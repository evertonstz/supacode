// Supacode-specific glue for the Muxy-protocol remote server (not ported from Muxy).
//
// Resolves each local git repository's GitHub owner (same source as the
// toolbar's `GitHubOwnerAvatar`: `GitClientDependency.remoteInfo`) and caches
// the owner avatar PNG in memory so `getProjectLogo` can serve it to remote
// clients on demand. Refreshes lazily as the repository list changes; offline
// or non-GitHub repos simply have no logo.

import Dependencies
import Foundation
import IdentifiedCollections
import SupacodeSettingsShared

@MainActor
final class RemoteProjectLogoCache {
  private static let logger = SupaLogger("RemoteProjectLogo")
  /// 128px covers a 64pt cell on a retina phone.
  private static let avatarPixelSize = 128

  @Dependency(GitClientDependency.self) private var gitClient

  private var pngDataByRepositoryID: [Repository.ID: Data] = [:]
  private var inFlightRepositoryIDs: Set<Repository.ID> = []
  /// Repos whose remote is missing / not GitHub / whose avatar 404ed; skipped
  /// for the rest of the session. Transient network errors are NOT recorded
  /// here, so a later refresh retries once the machine is back online.
  private var unavailableRepositoryIDs: Set<Repository.ID> = []

  /// Fired on the main actor each time a new logo lands in the cache, so the
  /// delegate can re-broadcast `projectsChanged` and clients re-fetch.
  var onLogoCached: ((Repository.ID) -> Void)?

  func pngData(for repositoryID: Repository.ID) -> Data? {
    pngDataByRepositoryID[repositoryID]
  }

  func hasLogo(for repositoryID: Repository.ID) -> Bool {
    pngDataByRepositoryID[repositoryID] != nil
  }

  /// Kicks off avatar resolution for any local git repository that has no
  /// cached logo, no in-flight fetch, and no recorded unavailability. Cheap to
  /// call repeatedly (the projects broadcast path calls it on every change).
  func refresh(repositories: IdentifiedArrayOf<Repository>) {
    for repository in repositories {
      // Remote (SSH) repos are skipped: `remoteInfo` shells out to local git.
      guard repository.isGitRepository, let rootURL = repository.localRootURL else { continue }
      let id = repository.id
      guard pngDataByRepositoryID[id] == nil,
        !inFlightRepositoryIDs.contains(id),
        !unavailableRepositoryIDs.contains(id)
      else { continue }
      inFlightRepositoryIDs.insert(id)
      Task { [weak self] in
        guard let self else { return }
        let outcome = await self.fetchLogo(rootURL: rootURL)
        self.inFlightRepositoryIDs.remove(id)
        switch outcome {
        case .fetched(let data):
          self.pngDataByRepositoryID[id] = data
          Self.logger.info("Cached project logo for \(id) (\(data.count) bytes)")
          self.onLogoCached?(id)
        case .unavailable:
          self.unavailableRepositoryIDs.insert(id)
        case .transientFailure:
          break  // Retry on a later refresh (e.g. offline at launch).
        }
      }
    }
  }

  private enum FetchOutcome {
    case fetched(Data)
    case unavailable
    case transientFailure
  }

  private func fetchLogo(rootURL: URL) async -> FetchOutcome {
    guard let info = await gitClient.remoteInfo(rootURL) else { return .unavailable }
    guard let url = URL(string: "https://github.com/\(info.owner).png?size=\(Self.avatarPixelSize)")
    else { return .unavailable }
    do {
      let (data, response) = try await URLSession.shared.data(from: url)
      guard let http = response as? HTTPURLResponse else { return .transientFailure }
      guard http.statusCode == 200, !data.isEmpty else { return .unavailable }
      return .fetched(data)
    } catch {
      Self.logger.warning("Avatar fetch failed for \(info.owner): \(error.localizedDescription)")
      return .transientFailure
    }
  }
}
