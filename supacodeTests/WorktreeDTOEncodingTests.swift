import Foundation
import Testing

@testable import supacode

struct WorktreeDTOEncodingTests {
  /// The Muxy mobile client decodes `branch` as a required non-optional string;
  /// a missing key throws and drops the entire worktree list. Guard that the
  /// key is always emitted, even for a detached / folder worktree (empty branch).
  @Test func alwaysEncodesBranchKey() throws {
    let dto = WorktreeDTO(
      id: UUID(),
      name: "netclode",
      path: "/repo",
      branch: "",
      isPrimary: true,
      createdAt: Date(timeIntervalSince1970: 0)
    )
    let raw = try JSONEncoder().encode(dto)
    let object = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    // Present, and a string (not null / absent).
    #expect(object["branch"] as? String == "")
  }

  @Test func encodesBranchValueWhenSet() throws {
    let dto = WorktreeDTO(
      id: UUID(),
      name: "feature",
      path: "/repo/feature",
      branch: "feature",
      isPrimary: false,
      createdAt: Date(timeIntervalSince1970: 0)
    )
    let raw = try JSONEncoder().encode(dto)
    let object = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(object["branch"] as? String == "feature")
    // Derived default: non-primary worktrees are removable.
    #expect(object["canBeRemoved"] as? Bool == true)
  }
}
