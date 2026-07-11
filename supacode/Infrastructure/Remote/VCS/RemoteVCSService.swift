// Supacode-specific glue for the Muxy-protocol remote server (not ported from Muxy).
//
// Pragmatic VCS backend for the remote delegate: shells out to `git -C <repo>`
// (and `gh` for pull requests) through the same `ShellClient` the rest of
// Supacode uses, and maps the results onto the ported Muxy VCS DTOs.

import Foundation
import SupacodeSettingsShared

nonisolated enum RemoteVCSError: LocalizedError {
  case projectNotFound
  case worktreeNotFound
  case invalidInput(String)
  case commandFailed(String)
  case ghUnavailable
  case timedOut(String)

  var errorDescription: String? {
    switch self {
    case .projectNotFound: "Project not found."
    case .worktreeNotFound: "Worktree not found."
    case .invalidInput(let message): message
    case .commandFailed(let message): message
    case .ghUnavailable:
      "GitHub CLI (gh) not found. Install it (https://cli.github.com) and make sure it is on your PATH."
    case .timedOut(let message): message
    }
  }
}

nonisolated struct RemoteVCSService: Sendable {
  static let diffPreviewLineLimit = 20000

  private static let logger = SupaLogger("RemoteVCS")
  private let shell: ShellClient
  private let prCache = RemoteVCSPRCache()

  init(shell: ShellClient = .live) {
    self.shell = shell
  }

  // MARK: - Process plumbing.

  /// Runs `git -C <repoPath> <arguments>` via `/usr/bin/env` (same invocation
  /// shape as `GitClient.runGit`). Throws `RemoteVCSError.commandFailed`
  /// carrying git's stderr so the server can surface it as a 500 message.
  @discardableResult
  private func git(_ arguments: [String], repoPath: String) async throws -> String {
    let env = URL(fileURLWithPath: "/usr/bin/env")
    do {
      return try await shell.run(env, ["git", "-C", repoPath] + arguments, nil).stdout
    } catch let error as ShellClientError {
      let message = Self.failureMessage(
        error, fallback: "git \(arguments.joined(separator: " ")) failed")
      Self.logger.error("git \(arguments.joined(separator: " ")) failed: \(message)")
      throw RemoteVCSError.commandFailed(message)
    }
  }

  /// Prefers stderr (where git / gh write diagnostics), then stdout, then a
  /// generic fallback naming the command.
  private static func failureMessage(_ error: ShellClientError, fallback: String) -> String {
    if !error.stderr.isEmpty { return error.stderr }
    if !error.stdout.isEmpty { return error.stdout }
    return fallback
  }

  /// Like `git(_:repoPath:)` but returns the failure output instead of
  /// throwing, for commands whose nonzero exit is informative (`git diff
  /// --no-index` exits 1 when files differ).
  private func gitAllowingFailure(_ arguments: [String], repoPath: String) async -> String {
    let env = URL(fileURLWithPath: "/usr/bin/env")
    do {
      return try await shell.run(env, ["git", "-C", repoPath] + arguments, nil).stdout
    } catch let error as ShellClientError {
      return error.stdout
    } catch {
      return ""
    }
  }

  /// Locates `gh` the same way `GithubCLIExecutableResolver` does, in a
  /// simplified form: fixed install locations first, then a login-shell
  /// `which` so version-manager PATH entries are honored.
  private func ghExecutableURL() async throws -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    let fallbacks = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "\(home)/.local/bin/gh"]
    if let found = fallbacks.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
      return URL(fileURLWithPath: found)
    }
    let which = URL(fileURLWithPath: "/usr/bin/which")
    if let output = try? await shell.runLogin(which, ["gh"], nil, log: false).stdout {
      let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        .split(whereSeparator: \.isNewline)
        .last
        .map(String.init)
      if let path, FileManager.default.isExecutableFile(atPath: path) {
        return URL(fileURLWithPath: path)
      }
    }
    throw RemoteVCSError.ghUnavailable
  }

  private func gh(_ arguments: [String], repoPath: String) async throws -> String {
    let executable = try await ghExecutableURL()
    do {
      return try await shell.run(executable, arguments, URL(fileURLWithPath: repoPath)).stdout
    } catch let error as ShellClientError {
      let message = Self.failureMessage(
        error, fallback: "gh \(arguments.joined(separator: " ")) failed")
      Self.logger.error("gh \(arguments.joined(separator: " ")) failed: \(message)")
      throw RemoteVCSError.commandFailed(message)
    }
  }

  /// Like `gh(_:repoPath:)` but returns "" instead of throwing (and does not
  /// log), for informational reads whose nonzero exit is expected — e.g.
  /// `gh pr view` exits 1 when the branch simply has no PR, which must not be
  /// surfaced as an error on every status poll.
  private func ghAllowingFailure(_ arguments: [String], repoPath: String) async -> String {
    guard let executable = try? await ghExecutableURL() else { return "" }
    do {
      return try await shell.run(executable, arguments, URL(fileURLWithPath: repoPath)).stdout
    } catch let error as ShellClientError {
      return error.stdout
    } catch {
      return ""
    }
  }

  // MARK: - Status.

  /// Branch, ahead/behind, and staged/changed files from a single
  /// `git status --porcelain=v2 --branch` pass, plus the default branch and the
  /// branch's pull-request status. The default-branch and PR lookups run
  /// concurrently with each other (the porcelain read is local and already
  /// done); the PR lookup is best-effort and never fails the status read.
  func status(repoPath: String, refreshPullRequest: Bool = false) async -> VCSStatusDTO? {
    guard let output = try? await git(["status", "--porcelain=v2", "--branch"], repoPath: repoPath)
    else {
      return nil
    }
    let parsed = Self.parsePorcelainV2(output)
    async let defaultBranchTask = defaultBranch(repoPath: repoPath)
    async let pullRequestTask = pullRequest(
      repoPath: repoPath,
      branch: parsed.branch,
      forceRefresh: refreshPullRequest
    )
    return VCSStatusDTO(
      branch: parsed.branch,
      aheadCount: parsed.ahead,
      behindCount: parsed.behind,
      hasUpstream: parsed.hasUpstream,
      stagedFiles: parsed.staged,
      changedFiles: parsed.changed,
      defaultBranch: await defaultBranchTask,
      pullRequest: await pullRequestTask
    )
  }

  /// The branch's pull-request status via `gh pr view`, served from a short-TTL
  /// cache. Best-effort: no branch, no PR, missing `gh`, or a non-GitHub remote
  /// all resolve to nil (and nil is cached so branches without a PR don't
  /// re-shell `gh` every poll).
  func pullRequest(
    repoPath: String,
    branch rawBranch: String,
    forceRefresh: Bool = false
  ) async -> VCSPullRequestDTO? {
    let branch = rawBranch.trimmingCharacters(in: .whitespacesAndNewlines)
    // `git status --porcelain=v2` reports a detached HEAD as `(detached)`.
    guard !branch.isEmpty, branch != "(detached)" else { return nil }
    let key = RemoteVCSPRCache.Key(repoPath: repoPath, branch: branch)
    if !forceRefresh, case .hit(let cached) = await prCache.lookup(key) { return cached }
    let info = await fetchPullRequest(repoPath: repoPath, branch: branch)
    await prCache.store(info, for: key)
    return info
  }

  private func fetchPullRequest(repoPath: String, branch: String) async -> VCSPullRequestDTO? {
    let output = await ghAllowingFailure(
      ["pr", "view", branch, "--json", RemoteVCSPRParser.jsonFields.joined(separator: ",")],
      repoPath: repoPath
    )
    return RemoteVCSPRParser.pullRequest(from: output)
  }

  func defaultBranch(repoPath: String) async -> String {
    if let output = try? await git(
      ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], repoPath: repoPath
    ) {
      let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
      if !ref.isEmpty {
        return ref.hasPrefix("origin/") ? String(ref.dropFirst("origin/".count)) : ref
      }
    }
    return "main"
  }

  struct PorcelainStatus {
    var branch: String = ""
    var ahead: Int = 0
    var behind: Int = 0
    var hasUpstream: Bool = false
    var staged: [GitFileDTO] = []
    var changed: [GitFileDTO] = []
  }

  /// Parses `git status --porcelain=v2 --branch`. Entry kinds handled:
  /// `1` (ordinary change), `2` (rename/copy), `u` (unmerged), `?` (untracked).
  static func parsePorcelainV2(_ output: String) -> PorcelainStatus {
    var result = PorcelainStatus()
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = String(rawLine)
      if line.hasPrefix("# branch.head ") {
        result.branch = String(line.dropFirst("# branch.head ".count))
      } else if line.hasPrefix("# branch.upstream ") {
        result.hasUpstream = true
      } else if line.hasPrefix("# branch.ab ") {
        let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
        for part in parts {
          if part.hasPrefix("+") { result.ahead = Int(part.dropFirst()) ?? 0 }
          if part.hasPrefix("-") { result.behind = Int(part.dropFirst()) ?? 0 }
        }
      } else if line.hasPrefix("1 ") {
        appendEntry(line: line, fixedFields: 8, renamed: false, into: &result)
      } else if line.hasPrefix("2 ") {
        appendEntry(line: line, fixedFields: 9, renamed: true, into: &result)
      } else if line.hasPrefix("u ") {
        appendUnmerged(line: line, into: &result)
      } else if line.hasPrefix("? ") {
        let path = String(line.dropFirst(2))
        result.changed.append(GitFileDTO(path: path, status: .untracked, isUntracked: true))
      }
    }
    return result
  }

  /// Drops `count` space-delimited fields and returns the remainder (which may
  /// itself contain spaces — porcelain v2 does not quote paths).
  private static func dropFields(_ line: String, count: Int) -> String? {
    var remainder = Substring(line)
    for _ in 0..<count {
      guard let space = remainder.firstIndex(of: " ") else { return nil }
      remainder = remainder[remainder.index(after: space)...]
    }
    return String(remainder)
  }

  private static func appendEntry(
    line: String,
    fixedFields: Int,
    renamed: Bool,
    into result: inout PorcelainStatus
  ) {
    let fields = line.split(separator: " ", omittingEmptySubsequences: false)
    guard fields.count > 1, fields[1].count == 2 else { return }
    let xStatus = fields[1].first.map(String.init) ?? "."
    let yStatus = fields[1].last.map(String.init) ?? "."
    guard var path = dropFields(line, count: fixedFields) else { return }
    if renamed, let tab = path.firstIndex(of: "\t") {
      // `2` entries carry `newPath<TAB>origPath`; surface the new path.
      path = String(path[..<tab])
    }
    if xStatus != "." {
      result.staged.append(
        GitFileDTO(path: path, status: statusDTO(for: xStatus), isUntracked: false))
    }
    if yStatus != "." {
      result.changed.append(
        GitFileDTO(path: path, status: statusDTO(for: yStatus), isUntracked: false))
    }
  }

  private static func appendUnmerged(line: String, into result: inout PorcelainStatus) {
    guard let path = dropFields(line, count: 10) else { return }
    result.changed.append(GitFileDTO(path: path, status: .unmerged, isUntracked: false))
  }

  /// Same mapping as Muxy's `toFileDTO` status-character switch.
  static func statusDTO(for character: String) -> GitFileStatusDTO {
    switch character {
    case "A": .added
    case "M": .modified
    case "D": .deleted
    case "R": .renamed
    case "C": .copied
    case "U": .unmerged
    case "?": .untracked
    default: .modified
    }
  }

  // MARK: - Mutations.

  func commit(repoPath: String, message: String, stageAll: Bool) async throws {
    if stageAll {
      try await git(["add", "-A"], repoPath: repoPath)
    }
    try await git(["commit", "-m", message], repoPath: repoPath)
  }

  func push(repoPath: String) async throws {
    do {
      try await git(["push"], repoPath: repoPath)
    } catch RemoteVCSError.commandFailed(let message) where message.contains("no upstream") {
      let branch = try await currentBranch(repoPath: repoPath)
      try await git(["push", "-u", "origin", branch], repoPath: repoPath)
    }
  }

  func pull(repoPath: String) async throws {
    try await git(["pull"], repoPath: repoPath)
  }

  func stageFiles(repoPath: String, paths: [String]) async throws {
    guard !paths.isEmpty else { return }
    try await git(["add", "--"] + paths, repoPath: repoPath)
  }

  func unstageFiles(repoPath: String, paths: [String]) async throws {
    guard !paths.isEmpty else { return }
    try await git(["restore", "--staged", "--"] + paths, repoPath: repoPath)
  }

  func discardFiles(repoPath: String, paths: [String], untrackedPaths: [String]) async throws {
    if !paths.isEmpty {
      try await git(["checkout", "--"] + paths, repoPath: repoPath)
    }
    // Untracked files have no committed state to restore; discarding them
    // means deleting them from disk (matching Muxy's discard semantics).
    let repoURL = URL(fileURLWithPath: repoPath)
    for relativePath in untrackedPaths {
      let target = repoURL.appending(path: relativePath)
      try? FileManager.default.removeItem(at: target)
    }
  }

  func currentBranch(repoPath: String) async throws -> String {
    let output = try await git(["rev-parse", "--abbrev-ref", "HEAD"], repoPath: repoPath)
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func listBranches(repoPath: String) async throws -> VCSBranchesDTO {
    let current = try await currentBranch(repoPath: repoPath)
    let output = try await git(["branch", "--format=%(refname:short)"], repoPath: repoPath)
    let locals =
      output
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    let defaultBranch = await defaultBranch(repoPath: repoPath)
    return VCSBranchesDTO(current: current, locals: locals, defaultBranch: defaultBranch)
  }

  func switchBranch(repoPath: String, branch: String) async throws {
    // Validate + pass after `--` so a remote-supplied name beginning with `-`
    // (e.g. `--discard-changes`, `--orphan`) can never be parsed as a flag.
    guard await isValidBranchName(repoPath: repoPath, branch: branch) else {
      throw RemoteVCSError.invalidInput("Invalid branch name: \(branch)")
    }
    try await git(["switch", "--", branch], repoPath: repoPath)
  }

  func createBranch(repoPath: String, name: String) async throws {
    guard await isValidBranchName(repoPath: repoPath, branch: name) else {
      throw RemoteVCSError.invalidInput("Invalid branch name: \(name)")
    }
    try await git(["switch", "-c", name, "--"], repoPath: repoPath)
  }

  // MARK: - Worktree checkout support.

  /// Local branch short-names. Best-effort: returns [] on failure so the
  /// worktree planner can still validate the rest of the request.
  func localBranches(repoPath: String) async -> [String] {
    let output = await gitAllowingFailure(
      ["branch", "--format=%(refname:short)"], repoPath: repoPath)
    return
      output
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  /// Whether `branch` is a syntactically valid git branch name, via
  /// `git check-ref-format --branch` (exit 0 == valid) — the same validator
  /// `GitClient` uses locally.
  func isValidBranchName(repoPath: String, branch: String) async -> Bool {
    guard !branch.isEmpty else { return false }
    let env = URL(fileURLWithPath: "/usr/bin/env")
    do {
      _ = try await shell.run(
        env, ["git", "-C", repoPath, "check-ref-format", "--branch", branch], nil
      )
      return true
    } catch {
      return false
    }
  }

  /// Checks out an existing branch into a new worktree directory via
  /// `git worktree add -- <directory> <branch>` — the exact invocation Muxy's
  /// own `GitWorktreeService` uses; the `--` disambiguates the path from the
  /// branch. Throws with git's stderr (e.g. "already checked out") so the
  /// server surfaces it as a 500 message.
  func addWorktreeCheckingOut(repoPath: String, directory: String, branch: String) async throws {
    try await git(["worktree", "add", "--", directory, branch], repoPath: repoPath)
  }

  // MARK: - Diff.

  func diff(repoPath: String, filePath: String, forceFull: Bool) async throws -> VCSDiffDTO {
    if await isBinary(repoPath: repoPath, filePath: filePath) {
      return VCSDiffDTO(
        filePath: filePath, rows: [], additions: 0, deletions: 0, truncated: false, isBinary: true
      )
    }
    var text = try await git(["diff", "--", filePath], repoPath: repoPath)
    if text.isEmpty {
      text = try await git(["diff", "--cached", "--", filePath], repoPath: repoPath)
    }
    if text.isEmpty {
      // Untracked file: `git diff --no-index` exits 1 when the file has
      // content, so read the diff off the failure output.
      text = await gitAllowingFailure(
        ["diff", "--no-index", "--", "/dev/null", filePath], repoPath: repoPath
      )
    }
    let limit = forceFull ? nil : Self.diffPreviewLineLimit
    let parsed = Self.parseUnifiedDiff(text, lineLimit: limit)
    return VCSDiffDTO(
      filePath: filePath,
      rows: parsed.rows,
      additions: parsed.additions,
      deletions: parsed.deletions,
      truncated: parsed.truncated,
      isBinary: false
    )
  }

  /// `git diff --numstat` prints `-<TAB>-<TAB>path` for binary files.
  private func isBinary(repoPath: String, filePath: String) async -> Bool {
    for extraArguments in [[String](), ["--cached"]] {
      let output = await gitAllowingFailure(
        ["diff", "--numstat"] + extraArguments + ["--", filePath], repoPath: repoPath
      )
      if output.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("-\t-\t") }) {
        return true
      }
    }
    return false
  }

  struct ParsedDiff {
    var rows: [VCSDiffRowDTO] = []
    var additions: Int = 0
    var deletions: Int = 0
    var truncated: Bool = false
  }

  /// Parses a unified diff into display rows: hunk headers, context lines,
  /// additions, and deletions with running old/new line numbers. File-header
  /// lines (`diff --git`, `index`, `---`, `+++`, mode lines) are skipped.
  static func parseUnifiedDiff(_ text: String, lineLimit: Int?) -> ParsedDiff {
    var result = ParsedDiff()
    var oldLine = 0
    var newLine = 0
    var inHunk = false
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if let limit = lineLimit, result.rows.count >= limit {
        result.truncated = true
        break
      }
      let line = String(rawLine)
      if line.hasPrefix("@@") {
        inHunk = true
        let numbers = hunkStartLines(line)
        oldLine = numbers.old
        newLine = numbers.new
        result.rows.append(
          VCSDiffRowDTO(
            kind: .hunk, oldLineNumber: nil, newLineNumber: nil, oldText: nil, newText: nil,
            text: line
          )
        )
        continue
      }
      guard inHunk else { continue }
      if line.hasPrefix("\\") { continue }  // "\ No newline at end of file"
      if line.hasPrefix("+") {
        let content = String(line.dropFirst())
        result.rows.append(
          VCSDiffRowDTO(
            kind: .addition, oldLineNumber: nil, newLineNumber: newLine, oldText: nil,
            newText: content, text: content
          )
        )
        result.additions += 1
        newLine += 1
      } else if line.hasPrefix("-") {
        let content = String(line.dropFirst())
        result.rows.append(
          VCSDiffRowDTO(
            kind: .deletion, oldLineNumber: oldLine, newLineNumber: nil, oldText: content,
            newText: nil, text: content
          )
        )
        result.deletions += 1
        oldLine += 1
      } else {
        let content = line.hasPrefix(" ") ? String(line.dropFirst()) : line
        result.rows.append(
          VCSDiffRowDTO(
            kind: .context, oldLineNumber: oldLine, newLineNumber: newLine, oldText: content,
            newText: content, text: content
          )
        )
        oldLine += 1
        newLine += 1
      }
    }
    return result
  }

  /// Extracts the starting old/new line numbers from `@@ -a[,b] +c[,d] @@`.
  private static func hunkStartLines(_ header: String) -> (old: Int, new: Int) {
    var old = 1
    var new = 1
    for token in header.split(separator: " ") {
      if token.hasPrefix("-") {
        old = Int(token.dropFirst().prefix(while: { $0 != "," })) ?? 1
      } else if token.hasPrefix("+") {
        new = Int(token.dropFirst().prefix(while: { $0 != "," })) ?? 1
      }
    }
    return (old, new)
  }

  // MARK: - Pull requests (gh CLI).

  func createPullRequest(
    repoPath: String,
    title: String,
    body: String,
    baseBranch: String?,
    draft: Bool
  ) async throws -> VCSCreatePRResultDTO {
    // Ensure the branch exists on the remote before gh tries to open a PR.
    try await push(repoPath: repoPath)
    var arguments = ["pr", "create", "--title", title, "--body", body]
    let trimmedBase = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmedBase, !trimmedBase.isEmpty {
      arguments += ["--base", trimmedBase]
    }
    if draft {
      arguments.append("--draft")
    }
    let output = try await gh(arguments, repoPath: repoPath)
    guard let url = Self.pullRequestURL(in: output) else {
      throw RemoteVCSError.commandFailed(
        "gh pr create succeeded but no PR URL was found in its output.")
    }
    let number = Int(url.split(separator: "/").last ?? "") ?? 0
    return VCSCreatePRResultDTO(url: url, number: number)
  }

  static func pullRequestURL(in output: String) -> String? {
    output
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .last { $0.hasPrefix("https://") && $0.contains("/pull/") }
  }

  func mergePullRequest(
    repoPath: String,
    number: Int,
    method: VCSMergeMethodDTO,
    deleteBranch: Bool
  ) async throws {
    var arguments = ["pr", "merge", String(number)]
    switch method {
    case .merge: arguments.append("--merge")
    case .squash: arguments.append("--squash")
    case .rebase: arguments.append("--rebase")
    }
    if deleteBranch {
      arguments.append("--delete-branch")
    }
    _ = try await gh(arguments, repoPath: repoPath)
  }
}
