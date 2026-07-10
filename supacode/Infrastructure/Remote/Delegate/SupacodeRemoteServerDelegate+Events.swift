// Supacode-specific glue for the Muxy-protocol remote server (not ported from
// Muxy; the observation / debounce structure mirrors Muxy's
// RemoteServerDelegate, MIT License, Copyright (c) 2026 Muxy).
//
// Event fan-out to connected clients: workspace / project snapshots are
// observation-tracked and re-broadcast with an 80ms debounce; terminal
// notifications are polled (see `startNotificationPolling`).

import Foundation
import Observation
import SupacodeSettingsShared

extension SupacodeRemoteServerDelegate {
  // MARK: - Ownership.

  func broadcastOwnership(paneID: UUID, owner: PaneOwnerDTO) {
    let dto = PaneOwnershipEventDTO(paneID: paneID, owner: owner)
    server?.broadcast(MuxyEvent(event: .paneOwnershipChanged, data: .paneOwnership(dto)))
  }

  // MARK: - Theme.

  /// Broadcasts the Mac's current terminal colors to connected clients when the
  /// runtime config (theme) changes. Skips when no colors can be read (e.g. no
  /// live surface yet). Mirrors Muxy's `broadcastTheme`.
  func broadcastTheme() {
    guard let dto = getDeviceTheme() else { return }
    server?.broadcast(MuxyEvent(event: .themeChanged, data: .deviceTheme(dto)))
  }

  // MARK: - Observation loops (ported structure from Muxy).

  func observeWorkspaceState() {
    withObservationTracking { [weak self] in
      _ = self?.workspaceSnapshots()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.scheduleWorkspaceBroadcast()
        self.observeWorkspaceState()
      }
    }
  }

  func observeProjectsState() {
    withObservationTracking { [weak self] in
      _ = self?.projectSnapshots()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.scheduleProjectsBroadcast()
        self.observeProjectsState()
      }
    }
  }

  /// 80ms debounce (Muxy's window) so a burst of state mutations produces one
  /// broadcast. `Task.sleep` is fine here: this is a service, not a reducer.
  func scheduleWorkspaceBroadcast() {
    workspaceBroadcastTask?.cancel()
    workspaceBroadcastTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(80))
      guard let self, !Task.isCancelled else { return }
      self.broadcastWorkspaces()
    }
  }

  func scheduleProjectsBroadcast() {
    projectsBroadcastTask?.cancel()
    projectsBroadcastTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(80))
      guard let self, !Task.isCancelled else { return }
      self.broadcastProjects()
    }
  }

  /// Per-client workspace snapshots: each authenticated client's viewed
  /// worktree for every repository. Each client browses worktrees
  /// independently, so this is resolved per client rather than from the shared
  /// selection. Reading each viewed worktree's live tab state here also arms the
  /// observation tracking, so a tab change on any viewed worktree re-broadcasts.
  func workspaceSnapshots() -> [(clientID: UUID, dto: WorkspaceDTO)] {
    guard let server else { return [] }
    var snapshots: [(clientID: UUID, dto: WorkspaceDTO)] = []
    for clientID in server.authenticatedClientIDs() {
      for repository in repositories {
        if let dto = getWorkspace(projectID: Self.wireID(for: repository.id), clientID: clientID) {
          snapshots.append((clientID, dto))
        }
      }
    }
    return snapshots
  }

  func broadcastWorkspaces() {
    for snapshot in workspaceSnapshots() {
      server?.send(
        MuxyEvent(event: .workspaceChanged, data: .workspace(snapshot.dto)),
        to: snapshot.clientID
      )
    }
  }

  func broadcastProjects() {
    logoCache.refresh(repositories: repositories)
    server?.broadcast(MuxyEvent(event: .projectsChanged, data: .projects(projectSnapshots())))
  }

  // MARK: - Notifications.

  /// Every terminal notification across all worktrees with live state, mapped
  /// onto the wire shape. `source` is always `.osc` (Supacode funnels hook and
  /// OSC notifications into one list); `areaID` is the worktree's synthetic
  /// area and `tabID` the hosting surface (wire tabs are surfaces).
  func listNotifications() -> [NotificationDTO] {
    var notifications: [NotificationDTO] = []
    for repository in repositories {
      let projectID = Self.wireID(for: repository.id)
      for worktree in repository.worktrees {
        guard let state = terminalManager.stateIfExists(for: worktree.id) else { continue }
        let worktreeID = Self.wireID(for: worktree.id)
        let areaID = Self.areaWireID(for: worktree.id)
        for notification in state.notifications {
          notifications.append(
            NotificationDTO(
              id: notification.id,
              paneID: notification.surfaceID,
              projectID: projectID,
              worktreeID: worktreeID,
              areaID: areaID,
              tabID: notification.surfaceID,
              source: .osc,
              title: notification.title,
              body: notification.body,
              timestamp: notification.createdAt,
              isRead: notification.isRead
            )
          )
        }
      }
    }
    return notifications.sorted { $0.timestamp > $1.timestamp }
  }

  func markNotificationRead(_ notificationID: UUID) {
    for repository in repositories {
      for worktree in repository.worktrees {
        guard let state = terminalManager.stateIfExists(for: worktree.id),
          state.notifications.contains(where: { $0.id == notificationID })
        else { continue }
        terminalManager.markNotificationRead(
          worktreeID: worktree.id, notificationID: notificationID)
        return
      }
    }
  }

  /// Records the notifications present at startup so they are not replayed as
  /// fresh `notificationReceived` events to newly connected clients.
  func seedSeenNotificationIDs() {
    seenNotificationIDs = Set(listNotifications().map(\.id))
  }

  /// Approximation: `WorktreeTerminalState.notifications` is
  /// `@ObservationIgnored` (and its `onNotificationReceived` callback is owned
  /// by `WorktreeTerminalManager`), so `withObservationTracking` cannot see new
  /// notifications. Poll once per second and broadcast only unseen ids.
  func startNotificationPolling() {
    notificationPollTask?.cancel()
    notificationPollTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self, !Task.isCancelled else { return }
        self.broadcastNewNotifications()
      }
    }
  }

  func broadcastNewNotifications() {
    let current = listNotifications()
    let currentIDs = Set(current.map(\.id))
    let newNotifications = current.filter { !seenNotificationIDs.contains($0.id) }
    // Prune ids for dismissed notifications so the set cannot grow forever.
    seenNotificationIDs = currentIDs
    guard !newNotifications.isEmpty else { return }
    for notification in newNotifications.sorted(by: { $0.timestamp < $1.timestamp }) {
      server?.broadcast(MuxyEvent(event: .notificationReceived, data: .notification(notification)))
    }
  }
}
