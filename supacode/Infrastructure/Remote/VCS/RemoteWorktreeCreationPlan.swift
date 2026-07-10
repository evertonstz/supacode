// Supacode-specific glue for the Muxy-protocol remote server (not ported from Muxy).
//
// Pure decision logic mapping a Muxy `vcsAddWorktree` request onto supacode's
// worktree model. Muxy sends a `name` (folder) + `branch` + `createBranch`
// toggle; supacode's own creation flow only ever creates a NEW branch and
// rejects existing names, so this decides — with no I/O — whether to drive the
// reducer's create-new path, shell a direct checkout of an existing branch, or
// reject with an exact, phone-visible message (instead of a silent timeout).

import Foundation

nonisolated enum RemoteWorktreeCreationPlan {
  enum Outcome: Equatable {
    /// Drive `RepositoriesFeature.createWorktreeInRepository` (new branch).
    /// `folderName` is nil when it matches supacode's default (the branch leaf).
    case createNewBranch(branch: String, folderName: String?)
    /// Check out an existing local branch via `git worktree add <dir> <branch>`.
    case checkoutExisting(branch: String, folderName: String?)
    /// Reject with a message the phone shows verbatim.
    case reject(String)
  }

  /// Git facts resolved from the live repo, passed in so `resolve` stays pure.
  struct GitFacts: Equatable {
    /// Local branch short-names.
    var localBranches: [String]
    /// Branch names already backing a worktree.
    var existingWorktreeBranches: [String]
    /// Result of `git check-ref-format --branch <branch>`.
    var branchIsValid: Bool
  }

  static func resolve(
    name: String,
    branch: String,
    createBranch: Bool,
    facts: GitFacts
  ) -> Outcome {
    let localBranches = facts.localBranches
    let existingWorktreeBranches = facts.existingWorktreeBranches
    let branchIsValid = facts.branchIsValid
    let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !branch.isEmpty else {
      return .reject("Branch name is required.")
    }
    guard !branch.contains(where: \.isWhitespace) else {
      return .reject("Branch names can't contain spaces.")
    }
    guard branchIsValid else {
      return .reject("Enter a valid git branch name and try again.")
    }

    // Muxy's `name` is the worktree folder; validate it the same way the
    // reducer's placement override does, and drop it when it matches the
    // default (branch leaf) so supacode keeps its normal placement.
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let folderError = WorktreePlacementOverride.nameValidationError(trimmedName) {
      return .reject(folderError)
    }
    let folderName: String? = (trimmedName.isEmpty || trimmedName == branch) ? nil : trimmedName

    let matches: (String) -> Bool = { $0.caseInsensitiveCompare(branch) == .orderedSame }
    if existingWorktreeBranches.contains(where: matches) {
      return .reject("A worktree for '\(branch)' already exists.")
    }
    let branchExists = localBranches.contains(where: matches)

    if createBranch {
      guard !branchExists else {
        return .reject("Branch '\(branch)' already exists. Turn off Create branch to check it out.")
      }
      return .createNewBranch(branch: branch, folderName: folderName)
    }
    guard branchExists else {
      return .reject("Branch '\(branch)' doesn't exist. Turn on Create branch to make it.")
    }
    return .checkoutExisting(branch: branch, folderName: folderName)
  }
}
