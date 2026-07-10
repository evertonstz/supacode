// Supacode-specific glue for the Muxy-protocol remote server (parser logic
// ported from Muxy's `GitPRParser`, MIT License, Copyright (c) 2026 Muxy).
//
// Maps a `gh pr view --json ...` payload onto `VCSPullRequestDTO` with the
// exact check-classification and `mergeable` semantics Muxy's own desktop app
// uses, so the wire values (check counts, rollup status, mergeable tri-state)
// are byte-identical to what the Muxy mobile client already renders.

import Foundation

nonisolated enum RemoteVCSPRParser {
  /// The `--json` field set to request from `gh pr view`. Mirrors the fields
  /// Muxy's `GitRepositoryService` reads so the payload carries everything the
  /// mapping below consumes.
  static let jsonFields = [
    "url", "number", "state", "isDraft", "baseRefName",
    "mergeable", "mergeStateStatus", "statusCheckRollup",
  ]

  /// Parses a single `gh pr view` JSON object. Returns nil when the payload
  /// lacks the required PR identity fields — e.g. the branch has no PR, so
  /// `gh` printed an error rather than an object.
  static func pullRequest(from json: String) -> VCSPullRequestDTO? {
    guard let data = json.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return pullRequest(from: object)
  }

  static func pullRequest(from json: [String: Any]) -> VCSPullRequestDTO? {
    guard let url = json["url"] as? String,
      let number = json["number"] as? Int,
      let state = json["state"] as? String
    else { return nil }

    let mergeable: Bool? =
      switch json["mergeable"] as? String {
      case "MERGEABLE": true
      case "CONFLICTING": false
      default: nil
      }
    let mergeStateRaw = (json["mergeStateStatus"] as? String) ?? ""
    let rollup = json["statusCheckRollup"] as? [[String: Any]] ?? []

    return VCSPullRequestDTO(
      url: url,
      number: number,
      state: state,
      isDraft: json["isDraft"] as? Bool ?? false,
      baseBranch: json["baseRefName"] as? String ?? "",
      mergeable: mergeable,
      mergeStateStatus: mergeStateRaw.isEmpty ? "UNKNOWN" : mergeStateRaw,
      checks: checks(from: rollup)
    )
  }

  /// Rolls up `statusCheckRollup` entries into pass/fail/pending counts and an
  /// aggregate status string (`"none"` / `"success"` / `"failure"` /
  /// `"pending"`), matching Muxy's `parseStatusChecks`.
  static func checks(from rollup: [[String: Any]]) -> VCSPRChecksDTO {
    guard !rollup.isEmpty else {
      return VCSPRChecksDTO(status: "none", passing: 0, failing: 0, pending: 0, total: 0)
    }

    var passing = 0
    var failing = 0
    var pending = 0
    for entry in rollup {
      switch classify(entry) {
      case .passing: passing += 1
      case .failing: failing += 1
      case .pending: pending += 1
      }
    }

    let total = passing + failing + pending
    let status: String =
      if failing > 0 {
        "failure"
      } else if pending > 0 {
        "pending"
      } else if passing > 0 {
        "success"
      } else {
        "none"
      }
    return VCSPRChecksDTO(
      status: status, passing: passing, failing: failing, pending: pending, total: total)
  }

  private enum Outcome {
    case passing
    case failing
    case pending
  }

  /// A single rollup entry is a `CheckRun` (Actions) or a `StatusContext`
  /// (external status). `CheckRun`s that have not `COMPLETED` are pending;
  /// otherwise the `conclusion` / `state` is bucketed exactly as Muxy does.
  private static func classify(_ entry: [String: Any]) -> Outcome {
    let raw: String =
      if entry["__typename"] as? String == "CheckRun" {
        if (entry["status"] as? String ?? "").uppercased() != "COMPLETED" {
          "PENDING"
        } else {
          (entry["conclusion"] as? String ?? "").uppercased()
        }
      } else {
        (entry["state"] as? String ?? "").uppercased()
      }

    switch raw {
    case "SUCCESS", "NEUTRAL", "SKIPPED":
      return .passing
    case "FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE":
      return .failing
    default:
      return .pending
    }
  }
}
