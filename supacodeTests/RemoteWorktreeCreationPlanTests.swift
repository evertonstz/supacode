import Foundation
import Testing

@testable import supacode

struct RemoteWorktreeCreationPlanTests {
  private func resolve(
    name: String = "feature",
    branch: String = "feature",
    createBranch: Bool = true,
    localBranches: [String] = ["main"],
    existingWorktreeBranches: [String] = ["main"],
    branchIsValid: Bool = true
  ) -> RemoteWorktreeCreationPlan.Outcome {
    RemoteWorktreeCreationPlan.resolve(
      name: name,
      branch: branch,
      createBranch: createBranch,
      facts: RemoteWorktreeCreationPlan.GitFacts(
        localBranches: localBranches,
        existingWorktreeBranches: existingWorktreeBranches,
        branchIsValid: branchIsValid
      )
    )
  }

  // MARK: - Create new branch.

  @Test func createNewBranchForFreshValidName() {
    #expect(
      resolve(name: "feature", branch: "feature")
        == .createNewBranch(branch: "feature", folderName: nil))
  }

  @Test func distinctFolderNameIsCarried() {
    // name differs from branch -> folder override preserved.
    #expect(
      resolve(name: "my-folder", branch: "feature")
        == .createNewBranch(branch: "feature", folderName: "my-folder")
    )
  }

  @Test func folderNameMatchingBranchIsDropped() {
    // name == branch -> nil so supacode keeps its default placement.
    if case .createNewBranch(_, let folderName) = resolve(name: "feature", branch: "feature") {
      #expect(folderName == nil)
    } else {
      Issue.record("expected createNewBranch")
    }
  }

  // MARK: - Checkout existing branch.

  @Test func checkoutExistingWhenCreateBranchOff() {
    #expect(
      resolve(name: "x", branch: "hotfix", createBranch: false, localBranches: ["main", "hotfix"])
        == .checkoutExisting(branch: "hotfix", folderName: "x")
    )
  }

  @Test func checkoutMissingBranchIsRejected() {
    guard
      case .reject(let message) = resolve(
        branch: "ghost", createBranch: false, localBranches: ["main"])
    else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("doesn't exist"))
  }

  // MARK: - Rejections.

  @Test func createBranchThatAlreadyExistsIsRejected() {
    guard
      case .reject(let message) = resolve(
        branch: "main", createBranch: true, localBranches: ["main"])
    else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("already exists"))
  }

  @Test func branchAlreadyBackingAWorktreeIsRejected() {
    guard
      case .reject(let message) = resolve(
        branch: "main",
        createBranch: false,
        localBranches: ["main"],
        existingWorktreeBranches: ["main"]
      )
    else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("worktree for 'main' already exists"))
  }

  @Test func emptyBranchIsRejected() {
    guard case .reject(let message) = resolve(branch: "   ") else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("required"))
  }

  @Test func whitespaceInBranchIsRejected() {
    guard case .reject(let message) = resolve(branch: "my branch") else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("spaces"))
  }

  @Test func invalidBranchNameIsRejected() {
    guard case .reject(let message) = resolve(branch: "bad~name", branchIsValid: false) else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("valid git branch"))
  }

  @Test func folderNameWithSlashIsRejected() {
    guard case .reject(let message) = resolve(name: "a/b", branch: "feature") else {
      Issue.record("expected reject")
      return
    }
    #expect(message.contains("slashes"))
  }

  // MARK: - Case-insensitive matching.

  @Test func existingBranchMatchIsCaseInsensitive() {
    // "Main" collides with local "main".
    guard case .reject = resolve(branch: "Main", createBranch: true, localBranches: ["main"]) else {
      Issue.record("expected reject on case-insensitive branch collision")
      return
    }
  }
}
