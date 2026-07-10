// Supacode-specific glue for the Muxy-protocol remote server (not ported from
// Muxy; the method surface mirrors Muxy's RemoteServerDelegate, MIT License,
// Copyright (c) 2026 Muxy).
//
// VCS methods bridge to `RemoteVCSService` (git / gh shell-outs) against the
// repo's active worktree path. Worktree add / remove go through the existing
// `RepositoriesFeature` actions so the sidebar refreshes like a local
// creation / deletion would, then poll store state for the outcome.

import ComposableArchitecture
import Foundation
import IdentifiedCollections
import SupacodeSettingsShared

extension SupacodeRemoteServerDelegate {
  /// The path VCS commands run in: the active worktree's working directory,
  /// falling back to the repository root.
  func repoPath(projectID: UUID) throws -> String {
    guard let repository = repository(for: projectID) else {
      throw RemoteVCSError.projectNotFound
    }
    if let worktree = activeWorktree(in: repository) {
      return worktree.workingDirectory.path(percentEncoded: false)
    }
    return repository.rootURL.path(percentEncoded: false)
  }

  func getVCSStatus(projectID: UUID) async -> VCSStatusDTO? {
    guard let repoPath = try? repoPath(projectID: projectID) else { return nil }
    return await vcs.status(repoPath: repoPath)
  }

  func vcsRefresh(projectID: UUID) async -> VCSStatusDTO? {
    // Git state is always read fresh; `refreshPullRequest` also bypasses the
    // PR cache so an explicit refresh re-fetches PR status (checks, mergeable)
    // rather than serving a value cached from a prior `getVCSStatus`.
    guard let repoPath = try? repoPath(projectID: projectID) else { return nil }
    return await vcs.status(repoPath: repoPath, refreshPullRequest: true)
  }

  func vcsCommit(projectID: UUID, message: String, stageAll: Bool) async throws {
    try await vcs.commit(
      repoPath: repoPath(projectID: projectID), message: message, stageAll: stageAll)
  }

  func vcsPush(projectID: UUID) async throws {
    try await vcs.push(repoPath: repoPath(projectID: projectID))
  }

  func vcsPull(projectID: UUID) async throws {
    try await vcs.pull(repoPath: repoPath(projectID: projectID))
  }

  func vcsStageFiles(projectID: UUID, paths: [String]) async throws {
    try await vcs.stageFiles(repoPath: repoPath(projectID: projectID), paths: paths)
  }

  func vcsUnstageFiles(projectID: UUID, paths: [String]) async throws {
    try await vcs.unstageFiles(repoPath: repoPath(projectID: projectID), paths: paths)
  }

  func vcsDiscardFiles(projectID: UUID, paths: [String], untrackedPaths: [String]) async throws {
    try await vcs.discardFiles(
      repoPath: repoPath(projectID: projectID),
      paths: paths,
      untrackedPaths: untrackedPaths
    )
  }

  func vcsListBranches(projectID: UUID) async throws -> VCSBranchesDTO {
    try await vcs.listBranches(repoPath: repoPath(projectID: projectID))
  }

  func vcsSwitchBranch(projectID: UUID, branch: String) async throws {
    try await vcs.switchBranch(repoPath: repoPath(projectID: projectID), branch: branch)
  }

  func vcsCreateBranch(projectID: UUID, name: String) async throws {
    try await vcs.createBranch(repoPath: repoPath(projectID: projectID), name: name)
  }

  func vcsGetDiff(projectID: UUID, filePath: String, forceFull: Bool) async throws -> VCSDiffDTO {
    try await vcs.diff(
      repoPath: repoPath(projectID: projectID),
      filePath: filePath,
      forceFull: forceFull
    )
  }

  func vcsCreatePR(
    projectID: UUID,
    title: String,
    body: String,
    baseBranch: String?,
    draft: Bool
  ) async throws -> VCSCreatePRResultDTO {
    try await vcs.createPullRequest(
      repoPath: repoPath(projectID: projectID),
      title: title,
      body: body,
      baseBranch: baseBranch,
      draft: draft
    )
  }

  func vcsMergePullRequest(
    projectID: UUID,
    number: Int,
    method: VCSMergeMethodDTO,
    deleteBranch: Bool
  ) async throws {
    try await vcs.mergePullRequest(
      repoPath: repoPath(projectID: projectID),
      number: number,
      method: method,
      deleteBranch: deleteBranch
    )
  }

  // MARK: - Worktree add / remove (via existing reducer actions).

  /// Muxy sends `name` (worktree folder), `branch`, and a `createBranch`
  /// toggle. Supacode's own creation flow only creates NEW branches (and
  /// rejects existing names), so `RemoteWorktreeCreationPlan` pre-validates the
  /// request against live git facts and picks one of three paths — instantly
  /// rejecting bad requests with an exact message rather than letting the
  /// reducer fail silently into a timeout.
  func vcsAddWorktree(
    projectID: UUID,
    name: String,
    branch: String,
    createBranch: Bool,
    baseBranch: String?
  ) async throws -> WorktreeDTO {
    guard let repository = repository(for: projectID) else {
      throw RemoteVCSError.projectNotFound
    }
    guard repository.isGitRepository else {
      throw RemoteVCSError.invalidInput("Worktrees are only supported for git repositories.")
    }

    let repoPath = repository.rootURL.path(percentEncoded: false)
    let trimmedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
    // Git facts for the pure planner.
    async let localBranchesTask = vcs.localBranches(repoPath: repoPath)
    async let branchValidTask = vcs.isValidBranchName(repoPath: repoPath, branch: trimmedBranch)
    let existingWorktreeBranches = repository.worktrees.compactMap { worktree in
      (worktree.kind == .git && worktree.isAttached) ? worktree.name : nil
    }
    let plan = RemoteWorktreeCreationPlan.resolve(
      name: name,
      branch: branch,
      createBranch: createBranch,
      facts: RemoteWorktreeCreationPlan.GitFacts(
        localBranches: await localBranchesTask,
        existingWorktreeBranches: existingWorktreeBranches,
        branchIsValid: await branchValidTask
      )
    )

    switch plan {
    case .reject(let message):
      throw RemoteVCSError.invalidInput(message)
    case .createNewBranch(let branch, let folderName):
      return try await createNewBranchWorktree(
        repository: repository,
        projectID: projectID,
        branch: branch,
        folderName: folderName,
        baseBranch: baseBranch
      )
    case .checkoutExisting(let branch, let folderName):
      return try await checkoutExistingWorktree(
        repository: repository,
        branch: branch,
        folderName: folderName
      )
    }
  }

  /// New-branch worktree via the reducer's create flow. A remote-tagged
  /// `pendingID` lets the poll distinguish success (the real worktree lands)
  /// from failure (the reducer drops our pending row without materializing a
  /// worktree) — so a rejected creation surfaces promptly instead of hanging.
  private func createNewBranchWorktree(
    repository: Repository,
    projectID: UUID,
    branch: String,
    folderName: String?,
    baseBranch: String?
  ) async throws -> WorktreeDTO {
    let trimmedBase = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
    let baseRefSource: RepositoriesFeature.WorktreeCreationBaseRefSource =
      (trimmedBase?.isEmpty == false) ? .explicit(trimmedBase) : .repositorySetting
    let placement = folderName.map { WorktreePlacementOverride(name: $0) }
    let pendingID = WorktreeID("pending:remote:\(UUID().uuidString)")
    store.send(
      .repositories(
        .createWorktreeInRepository(
          repositoryID: repository.id,
          nameSource: .explicit(branch),
          baseRefSource: baseRefSource,
          fetchOrigin: false,
          placement: placement,
          pendingID: pendingID
        )
      )
    )
    // ~20s bound. Each tick: real worktree present -> success; else if our
    // pending row is gone the reducer rejected/failed the creation.
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(500))
      if let created = materializedWorktree(in: repository.id, branch: branch) {
        return worktreeDTO(created)
      }
      let pendingPresent = store.repositories.pendingWorktrees.contains { $0.id == pendingID }
      if !pendingPresent {
        throw RemoteVCSError.commandFailed(
          "Worktree creation was rejected. Check Supacode for details."
        )
      }
    }
    throw RemoteVCSError.timedOut("Worktree creation did not complete in time.")
  }

  /// Checks out an existing branch into a new worktree via a direct
  /// `git worktree add`, placed with the same base-directory rules as a local
  /// creation, then reloads repositories so the worktree wires into the
  /// sidebar. This is the one path that bypasses the reducer's create pipeline
  /// (Supacode has no existing-branch creation action).
  private func checkoutExistingWorktree(
    repository: Repository,
    branch: String,
    folderName: String?
  ) async throws -> WorktreeDTO {
    @Shared(.settingsFile) var settingsFile
    @Shared(.repositorySettings(repository.rootURL, host: repository.host)) var repositorySettings
    let baseDirectory = SupacodePaths.worktreeBaseDirectory(
      for: repository.rootURL,
      globalDefaultPath: settingsFile.global.defaultWorktreeBaseDirectoryPath,
      repositoryOverridePath: repositorySettings.worktreeBaseDirectoryPath
    )
    let directory = SupacodePaths.previewWorktreeDirectory(
      defaultBaseDirectory: baseDirectory,
      repositoryRootURL: repository.rootURL,
      nameOverride: folderName,
      pathOverride: nil,
      branchName: branch
    )
    try await vcs.addWorktreeCheckingOut(
      repoPath: repository.rootURL.path(percentEncoded: false),
      directory: directory.path(percentEncoded: false),
      branch: branch
    )
    store.send(.repositories(.reloadRepositories(animated: false)))
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(500))
      if let created = materializedWorktree(in: repository.id, branch: branch) {
        return worktreeDTO(created)
      }
    }
    throw RemoteVCSError.timedOut("Worktree checkout did not complete in time.")
  }

  /// The materialized (non-pending) worktree backing `branch`, re-read from
  /// live store state.
  private func materializedWorktree(in repositoryID: Repository.ID, branch: String) -> Worktree? {
    store.repositories.repositories[id: repositoryID]?.worktrees.first { $0.name == branch }
  }

  /// Approximation: routes through `deleteWorktreeApply` (the confirmed-delete
  /// arm) so removal matches the sidebar's delete path — terminal teardown,
  /// selection promotion, branch deletion per settings — then polls for the
  /// worktree to leave store state.
  func vcsRemoveWorktree(projectID: UUID, worktreeID: UUID) async throws {
    guard let repository = repository(for: projectID) else {
      throw RemoteVCSError.projectNotFound
    }
    guard
      let worktree = repository.worktrees.first(where: { Self.wireID(for: $0.id) == worktreeID })
    else {
      throw RemoteVCSError.worktreeNotFound
    }
    guard !Self.isPrimaryWorktree(worktree) else {
      throw RemoteVCSError.invalidInput("The primary worktree cannot be removed.")
    }
    store.send(.repositories(.deleteWorktreeApply(worktree.id, repository.id)))
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(500))
      let stillPresent = self.repository(for: projectID)?.worktrees[id: worktree.id] != nil
      if !stillPresent { return }
    }
    throw RemoteVCSError.timedOut("Worktree removal did not complete in time.")
  }
}
