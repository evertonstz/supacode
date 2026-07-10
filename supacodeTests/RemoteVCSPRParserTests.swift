import Foundation
import Testing

@testable import supacode

struct RemoteVCSPRParserTests {
  // MARK: - Identity / field mapping.

  @Test func parsesFullPullRequestObject() throws {
    let json = """
      {
        "url": "https://github.com/muxy-app/demo/pull/42",
        "number": 42,
        "state": "OPEN",
        "isDraft": true,
        "baseRefName": "main",
        "mergeable": "MERGEABLE",
        "mergeStateStatus": "CLEAN",
        "statusCheckRollup": []
      }
      """
    let pullRequest = try #require(RemoteVCSPRParser.pullRequest(from: json))
    #expect(pullRequest.url == "https://github.com/muxy-app/demo/pull/42")
    #expect(pullRequest.number == 42)
    #expect(pullRequest.state == "OPEN")
    #expect(pullRequest.isDraft)
    #expect(pullRequest.baseBranch == "main")
    #expect(pullRequest.mergeable == true)
    #expect(pullRequest.mergeStateStatus == "CLEAN")
    #expect(pullRequest.checks.status == "none")
  }

  @Test func returnsNilWhenRequiredFieldsAreMissing() {
    // Missing `number`.
    #expect(RemoteVCSPRParser.pullRequest(from: #"{ "url": "u", "state": "OPEN" }"#) == nil)
    // `gh` prints an error line, not JSON, when the branch has no PR.
    #expect(
      RemoteVCSPRParser.pullRequest(from: "no pull requests found for branch \"feature\"") == nil)
    #expect(RemoteVCSPRParser.pullRequest(from: "") == nil)
  }

  @Test func defaultsOptionalFields() throws {
    let pullRequest = try #require(
      RemoteVCSPRParser.pullRequest(from: #"{ "url": "u", "number": 1, "state": "OPEN" }"#)
    )
    #expect(pullRequest.isDraft == false)
    #expect(pullRequest.baseBranch == "")
    #expect(pullRequest.mergeable == nil)
    // Empty / absent `mergeStateStatus` normalizes to "UNKNOWN".
    #expect(pullRequest.mergeStateStatus == "UNKNOWN")
  }

  // MARK: - Mergeable tri-state.

  @Test func mapsMergeableTriState() throws {
    func mergeable(_ raw: String) -> Bool?? {
      RemoteVCSPRParser.pullRequest(
        from: #"{ "url": "u", "number": 1, "state": "OPEN", "mergeable": "\#(raw)" }"#
      )?.mergeable
    }
    #expect(mergeable("MERGEABLE") == .some(.some(true)))
    #expect(mergeable("CONFLICTING") == .some(.some(false)))
    #expect(mergeable("UNKNOWN") == .some(.none))
  }

  // MARK: - Check rollup classification.

  @Test func emptyRollupIsNoneStatus() {
    let checks = RemoteVCSPRParser.checks(from: [])
    #expect(checks.status == "none")
    #expect(checks.total == 0)
  }

  @Test func classifiesMixedCheckOutcomes() {
    let rollup: [[String: Any]] = [
      // Completed Actions check that succeeded -> passing.
      ["__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SUCCESS"],
      // Neutral / skipped also count as passing (matches Muxy).
      ["__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SKIPPED"],
      // External status context that failed -> failing.
      ["__typename": "StatusContext", "state": "FAILURE"],
      // In-flight Actions check (not COMPLETED) -> pending regardless of conclusion.
      ["__typename": "CheckRun", "status": "IN_PROGRESS", "conclusion": ""],
    ]
    let checks = RemoteVCSPRParser.checks(from: rollup)
    #expect(checks.passing == 2)
    #expect(checks.failing == 1)
    #expect(checks.pending == 1)
    #expect(checks.total == 4)
    // Any failure dominates the aggregate status.
    #expect(checks.status == "failure")
  }

  @Test func aggregateStatusPrecedence() {
    // No failures, some pending -> "pending".
    let pending = RemoteVCSPRParser.checks(from: [
      ["__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SUCCESS"],
      ["__typename": "CheckRun", "status": "QUEUED", "conclusion": ""],
    ])
    #expect(pending.status == "pending")

    // All passing -> "success".
    let success = RemoteVCSPRParser.checks(from: [
      ["__typename": "StatusContext", "state": "SUCCESS"],
      ["__typename": "CheckRun", "status": "COMPLETED", "conclusion": "NEUTRAL"],
    ])
    #expect(success.status == "success")
    #expect(success.passing == 2)
  }
}
