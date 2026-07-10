// Supacode-specific glue for the Muxy-protocol remote server (not ported from Muxy).
//
// Short-TTL cache of `gh pr view` results keyed by repo path + branch. Muxy's
// desktop caches PR info to keep its git panel responsive under repeated status
// reads; this mirrors that so `getVCSStatus` / `vcsRefresh` don't pay a `gh`
// network round-trip on every call within the TTL window.

import Foundation

actor RemoteVCSPRCache {
  struct Key: Hashable, Sendable {
    let repoPath: String
    let branch: String
  }

  enum Lookup: Sendable {
    /// Fresh entry. The associated value is nil when the branch is known to
    /// have no PR — a negative result worth caching so branches without a PR
    /// don't re-shell `gh` on every status read.
    case hit(VCSPullRequestDTO?)
    case miss
  }

  private struct Entry {
    let pullRequest: VCSPullRequestDTO?
    let storedAt: ContinuousClock.Instant
  }

  private let ttl: Duration
  private let clock: ContinuousClock
  private var entries: [Key: Entry] = [:]

  init(ttl: Duration = .seconds(30)) {
    self.ttl = ttl
    self.clock = ContinuousClock()
  }

  func lookup(_ key: Key) -> Lookup {
    guard let entry = entries[key], entry.storedAt.duration(to: clock.now) < ttl else {
      return .miss
    }
    return .hit(entry.pullRequest)
  }

  func store(_ pullRequest: VCSPullRequestDTO?, for key: Key) {
    entries[key] = Entry(pullRequest: pullRequest, storedAt: clock.now)
  }
}
