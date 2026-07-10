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
    try await vcs.commit(repoPath: repoPath(projectID: projectID), message: message, stageAll: stageAll)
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

  /// Approximation: Supacode's creation flow (`createWorktreeInRepository`)
  /// derives the worktree from a single branch name, so `name` is ignored in
  /// favor of `branch`, and `createBranch == false` (checkout of an existing
  /// branch) follows the same path — the flow reuses an existing local branch
  /// of that name. The action is fired into the store (so the sidebar,
  /// pending rows, and terminal wiring behave exactly like a local creation)
  /// and the store is then polled for the materialized worktree.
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
    let branchName = branch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !branchName.isEmpty else {
      throw RemoteVCSError.invalidInput("Branch name is required.")
    }
    if repository.worktrees.contains(where: { $0.name == branchName }) {
      throw RemoteVCSError.invalidInput("A worktree for this branch already exists.")
    }
    let trimmedBase = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
    let baseRefSource: RepositoriesFeature.WorktreeCreationBaseRefSource =
      (createBranch && trimmedBase?.isEmpty == false)
      ? .explicit(trimmedBase) : .repositorySetting
    store.send(
      .repositories(
        .createWorktreeInRepository(
          repositoryID: repository.id,
          nameSource: .explicit(branchName),
          baseRefSource: baseRefSource,
          fetchOrigin: false
        )
      )
    )
    // Poll for the worktree to materialize (creation runs the git stream +
    // reload pipeline). 60s bound; failures surface as a timeout with the
    // Supacode-side alert carrying the specifics.
    for _ in 0..<120 {
      try await Task.sleep(for: .milliseconds(500))
      let created = self.repository(for: projectID)?.worktrees.first { $0.name == branchName }
      if let created {
        return worktreeDTO(created)
      }
    }
    throw RemoteVCSError.timedOut("Worktree creation did not complete in time.")
  }

  /// Approximation: routes through `deleteWorktreeApply` (the confirmed-delete
  /// arm) so removal matches the sidebar's delete path — terminal teardown,
  /// selection promotion, branch deletion per settings — then polls for the
  /// worktree to leave store state.
  func vcsRemoveWorktree(projectID: UUID, worktreeID: UUID) async throws {
    guard let repository = repository(for: projectID) else {
      throw RemoteVCSError.projectNotFound
    }
    guard let worktree = repository.worktrees.first(where: { Self.wireID(for: $0.id) == worktreeID })
    else {
      throw RemoteVCSError.worktreeNotFound
    }
    guard !Self.isPrimaryWorktree(worktree) else {
      throw RemoteVCSError.invalidInput("The primary worktree cannot be removed.")
    }
    store.send(.repositories(.deleteWorktreeApply(worktree.id, repository.id)))
    for _ in 0..<120 {
      try await Task.sleep(for: .milliseconds(500))
      let stillPresent = self.repository(for: projectID)?.worktrees[id: worktree.id] != nil
      if !stillPresent { return }
    }
    throw RemoteVCSError.timedOut("Worktree removal did not complete in time.")
  }
}
