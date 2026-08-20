// Supacode-specific glue for the Muxy-protocol remote server (not ported from
// Muxy; the auth / pane / event structure mirrors Muxy's RemoteServerDelegate,
// MIT License, Copyright (c) 2026 Muxy).
//
// Maps the Muxy remote protocol onto Supacode's domain:
//   muxy "project"  -> Supacode `Repository`
//   muxy "worktree" -> Supacode `Worktree`
//   muxy "tab"      -> one live terminal surface (surface UUID doubles as the
//                      wire tab id AND paneID; Supacode's `TerminalTabID` never
//                      goes on the wire)
//   muxy "tabArea"  -> a single synthetic area per worktree
// Repository / worktree wire UUIDs are derived from their path-based string
// ids via `RemoteWireID`; reverse resolution re-derives over live state.

import AppKit
import ComposableArchitecture
import Foundation
import IdentifiedCollections
import OrderedCollections
import SupacodeSettingsShared

@MainActor
final class SupacodeRemoteServerDelegate: MuxyRemoteServerDelegate {
  static let logger = SupaLogger("RemoteServerDelegate")
  static let defaultLocalWorkspaceName = "Local"

  let store: StoreOf<AppFeature>
  let terminalManager: WorktreeTerminalManager
  let vcs = RemoteVCSService()
  let logoCache = RemoteProjectLogoCache()
  weak var server: MuxyRemoteServer?

  var workspaceBroadcastTask: Task<Void, Never>?
  var projectsBroadcastTask: Task<Void, Never>?
  var notificationPollTask: Task<Void, Never>?
  /// Per-client viewed worktree, keyed `[clientID: [repositoryID: worktreeID]]`.
  /// Each connected client browses worktrees independently of the Mac's global
  /// selection (and of other clients), so `getWorkspace` / `workspaceChanged`
  /// are resolved and broadcast per client rather than from the shared
  /// selection. Cleared on disconnect.
  var clientViewedWorktree: [UUID: [Repository.ID: Worktree.ID]] = [:]
  /// Notification ids already forwarded (or present at startup); only ids
  /// outside this set broadcast `notificationReceived`.
  var seenNotificationIDs: Set<UUID> = []
  /// Observer for `.ghosttyRuntimeConfigDidChange` (the Mac's terminal theme
  /// changed); removed on deinit.
  var themeChangeObserver: NSObjectProtocol?

  init(store: StoreOf<AppFeature>, terminalManager: WorktreeTerminalManager) {
    self.store = store
    self.terminalManager = terminalManager
    PaneOwnershipStore.shared.onOwnershipChanged = { [weak self] paneID, owner in
      // Released back to the Mac (explicit release or client disconnect):
      // stop streaming PTY bytes for the pane.
      if case .mac = owner {
        RemoteTerminalStreamer.shared.detach(paneID: paneID)
      }
      // Recolor the surface to reflect its new owner: a remote client's stored
      // theme when it takes over, the Mac's base theme when it returns.
      self?.applyOwnerTheme(paneID: paneID, owner: owner)
      // Nudge the Mac-side NSView to reflow to its own bounds now that
      // ownership changed (the resize guard no-ops while remote-owned).
      RemoteSurfaceLocator.surfaceView(for: paneID)?.remoteOwnershipDidChange()
      self?.broadcastOwnership(paneID: paneID, owner: owner)
    }
    // A freshly cached logo changes the project snapshot's `logo` token;
    // rebroadcast so clients re-fetch via `getProjectLogo`.
    logoCache.onLogoCached = { [weak self] _ in
      self?.scheduleProjectsBroadcast()
    }
    logoCache.refresh(repositories: store.repositories.repositories)
    seedSeenNotificationIDs()
    observeWorkspaceState()
    observeProjectsState()
    startNotificationPolling()
    // Observe the Ghostty runtime's config-change signal (the Mac's terminal
    // theme changed) and rebroadcast the device theme. This is a service
    // observing a runtime notification (exactly what Muxy does with
    // `.themeDidChange`), NOT reducer-to-reducer communication, so it is within
    // the CLAUDE.md "no NSNotification between reducers" rule.
    themeChangeObserver = NotificationCenter.default.addObserver(
      forName: .ghosttyRuntimeConfigDidChange,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.broadcastTheme()
      }
    }
  }

  isolated deinit {
    workspaceBroadcastTask?.cancel()
    projectsBroadcastTask?.cancel()
    notificationPollTask?.cancel()
    if let themeChangeObserver {
      NotificationCenter.default.removeObserver(themeChangeObserver)
    }
  }

  // MARK: - Wire id mapping.

  var repositories: IdentifiedArrayOf<Repository> {
    store.repositories.repositories
  }

  static func wireID(for repositoryID: Repository.ID) -> UUID {
    RemoteWireID.uuid(for: repositoryID.rawValue)
  }

  static func wireID(for worktreeID: Worktree.ID) -> UUID {
    RemoteWireID.uuid(for: worktreeID.rawValue)
  }

  /// The synthetic single tab-area of a worktree's workspace.
  static func areaWireID(for worktreeID: Worktree.ID) -> UUID {
    RemoteWireID.uuid(for: "area:" + worktreeID.rawValue)
  }

  func repository(for projectID: UUID) -> Repository? {
    repositories.first { Self.wireID(for: $0.id) == projectID }
  }

  func worktree(projectID: UUID, worktreeID: UUID) -> Worktree? {
    repository(for: projectID)?.worktrees.first { Self.wireID(for: $0.id) == worktreeID }
  }

  /// Mirrors `RepositoriesFeature.State.isMainWorktree`: the primary worktree
  /// is the one whose working directory IS the repository root.
  static func isPrimaryWorktree(_ worktree: Worktree) -> Bool {
    worktree.workingDirectory.standardizedFileURL == worktree.repositoryRootURL.standardizedFileURL
  }

  /// The worktree a muxy client acts on for this repository: the globally
  /// selected worktree when it belongs to the repo, else the primary worktree
  /// when it already has live terminal state, else nil.
  func activeWorktree(in repository: Repository) -> Worktree? {
    if let selectedID = store.repositories.selectedWorktreeID,
      let selected = repository.worktrees[id: selectedID]
    {
      return selected
    }
    if let primary = repository.worktrees.first(where: Self.isPrimaryWorktree),
      terminalManager.hostIfExists(for: primary.id) != nil
    {
      return primary
    }
    return nil
  }

  // MARK: - Projects / workspaces.

  func projectSnapshots() -> [ProjectDTO] {
    repositories.enumerated().map { index, repository in
      Self.projectDTO(
        repository,
        sortOrder: index,
        logoToken: logoToken(for: repository.id),
        iconColor: iconColor(for: repository.id)
      )
    }
  }

  /// The user's sidebar color for a repository as an `#RRGGBB` hex string. The
  /// Muxy mobile app renders `iconColor` as either a hex or a named swatch, so
  /// we send the exact hex — any color the user picks reproduces faithfully.
  /// Reads the shared, persisted sidebar state, so a recolor re-fires
  /// `projectsChanged` via observation.
  func iconColor(for repositoryID: Repository.ID) -> String? {
    guard let color = store.repositories.sidebar.sections[repositoryID]?.color else { return nil }
    return Self.srgbHex(for: color)
  }

  /// A repository color resolved to an `#RRGGBB` sRGB string.
  static func srgbHex(for color: RepositoryColor) -> String {
    let sRGB = color.nsColor.usingColorSpace(.sRGB) ?? .black
    return String(
      format: "#%02X%02X%02X",
      Int((sRGB.redComponent * 255).rounded()),
      Int((sRGB.greenComponent * 255).rounded()),
      Int((sRGB.blueComponent * 255).rounded())
    )
  }

  /// Opaque stable token advertised in `ProjectDTO.logo` once (and only once)
  /// the avatar is cached; its presence tells the client a logo is fetchable
  /// via `getProjectLogo`.
  func logoToken(for repositoryID: Repository.ID) -> String? {
    guard logoCache.hasLogo(for: repositoryID) else { return nil }
    return String(Self.wireID(for: repositoryID).uuidString.prefix(8)).lowercased()
  }

  static func projectDTO(
    _ repository: Repository,
    sortOrder: Int,
    logoToken: String? = nil,
    iconColor: String? = nil
  ) -> ProjectDTO {
    let workspaceID: UUID
    let workspaceName: String
    let workspaceKind: WorkspaceKindDTO
    if let host = repository.host {
      workspaceID = RemoteWireID.uuid(for: host.authority)
      workspaceName = host.alias
      workspaceKind = .ssh
    } else {
      workspaceID = WorkspaceInfoDTO.defaultLocalID
      workspaceName = defaultLocalWorkspaceName
      workspaceKind = .local
    }
    return ProjectDTO(
      id: wireID(for: repository.id),
      name: repository.name,
      path: repository.rootURL.path(percentEncoded: false),
      sortOrder: sortOrder,
      // Supacode has no repository creation timestamp; epoch keeps the wire
      // field stable across launches.
      createdAt: Date(timeIntervalSince1970: 0),
      logo: logoToken,
      iconColor: iconColor,
      worktreesEnabled: repository.isGitRepository,
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      workspaceKind: workspaceKind
    )
  }

  func workspaceProjectSnapshots() -> [(workspace: WorkspaceInfoDTO, projects: [ProjectDTO])] {
    let projects = projectSnapshots()
    let localProjects = projects.filter { $0.workspaceKind == .local }
    var snapshots: [(workspace: WorkspaceInfoDTO, projects: [ProjectDTO])] = [
      (
        WorkspaceInfoDTO(
          id: WorkspaceInfoDTO.defaultLocalID,
          name: Self.defaultLocalWorkspaceName,
          kind: .local,
          isDefault: true,
          projectCount: localProjects.count
        ),
        localProjects
      )
    ]
    // One ssh workspace per distinct RemoteHost, in first-seen repo order.
    var seenHostIDs: Set<UUID> = []
    for repository in repositories {
      guard let host = repository.host else { continue }
      let hostID = RemoteWireID.uuid(for: host.authority)
      guard seenHostIDs.insert(hostID).inserted else { continue }
      let hostProjects = projects.filter { $0.workspaceID == hostID }
      snapshots.append(
        (
          WorkspaceInfoDTO(
            id: hostID,
            name: host.alias,
            kind: .ssh,
            projectCount: hostProjects.count
          ),
          hostProjects
        )
      )
    }
    return snapshots
  }

  func listProjects() -> [ProjectDTO] {
    projectSnapshots()
  }

  func listWorkspaces() -> [WorkspaceInfoDTO] {
    workspaceProjectSnapshots().map(\.workspace)
  }

  func listProjectsByWorkspace(workspaceID: UUID) -> [ProjectDTO] {
    workspaceProjectSnapshots().first { $0.workspace.id == workspaceID }?.projects ?? []
  }

  func selectProject(_ projectID: UUID, clientID: UUID) {
    guard let repository = repository(for: projectID) else { return }
    // Opening a project pins the client's viewed worktree to its current
    // choice (or the repo default). It does NOT touch the Mac's global
    // selection — each client browses independently.
    guard let worktree = viewedWorktree(projectID: projectID, clientID: clientID) else { return }
    setViewedWorktree(worktree.id, repositoryID: repository.id, clientID: clientID)
    materializeIfPersisted(worktree)
    pushWorkspace(projectID: projectID, clientID: clientID)
  }

  func setViewedWorktree(_ worktreeID: Worktree.ID, repositoryID: Repository.ID, clientID: UUID) {
    clientViewedWorktree[clientID, default: [:]][repositoryID] = worktreeID
  }

  /// Restores a worktree that already has a persisted layout (tabs / zmx
  /// sessions on disk from a prior run) but no live state yet — so a client
  /// viewing it sees its saved tabs without the Mac having to select it first.
  /// Only worktrees with a snapshot are materialized: a truly-new worktree (no
  /// saved layout) stays empty until an explicit `createTab`, so this never
  /// spawns a fresh shell on mere navigation.
  func materializeIfPersisted(_ worktree: Worktree) {
    // Persisted layouts are all hydrated into the store at launch, so a cold
    // worktree with saved tabs already has a non-empty layout but no host. A
    // truly-new worktree has no panes, so navigation alone never spawns a shell.
    guard terminalManager.hostIfExists(for: worktree.id) == nil,
      terminalManager.layoutState(for: worktree.id)?.layout.panes.isEmpty == false
    else { return }
    // Building the host attaches the hydrated layout and wakes its surfaces.
    _ = terminalManager.host(for: worktree)
  }

  /// Sends one client the workspace snapshot for its currently-viewed worktree
  /// of `projectID` (empty tab area when that worktree has no live state yet).
  func pushWorkspace(projectID: UUID, clientID: UUID) {
    guard let dto = getWorkspace(projectID: projectID, clientID: clientID) else { return }
    server?.send(MuxyEvent(event: .workspaceChanged, data: .workspace(dto)), to: clientID)
  }

  // MARK: - Worktrees.

  func worktreeDTO(_ worktree: Worktree) -> WorktreeDTO {
    let isPrimary = Self.isPrimaryWorktree(worktree)
    return WorktreeDTO(
      id: Self.wireID(for: worktree.id),
      name: worktree.name,
      path: worktree.workingDirectory.path(percentEncoded: false),
      // For attached git worktrees Supacode's `name` IS the branch name;
      // detached / folder worktrees have no branch, so send "" (the client
      // requires a non-optional string and falls back to `name` for display).
      branch: (worktree.kind == .git && worktree.isAttached) ? worktree.name : "",
      isPrimary: isPrimary,
      canBeRemoved: !isPrimary,
      createdAt: worktree.createdAt ?? Date(timeIntervalSince1970: 0)
    )
  }

  func listWorktrees(projectID: UUID) -> [WorktreeDTO] {
    guard let repository = repository(for: projectID) else { return [] }
    return repository.worktrees.map(worktreeDTO)
  }

  func selectWorktree(projectID: UUID, worktreeID: UUID, clientID: UUID) {
    guard let repository = repository(for: projectID),
      let worktree = worktree(projectID: projectID, worktreeID: worktreeID)
    else { return }
    // Per-client view change only; the Mac's global selection is untouched, so
    // switching worktrees on one client never drags the Mac or other clients.
    setViewedWorktree(worktree.id, repositoryID: repository.id, clientID: clientID)
    materializeIfPersisted(worktree)
    pushWorkspace(projectID: projectID, clientID: clientID)
  }

  // MARK: - Workspace layout.

  func getWorkspace(projectID: UUID, clientID: UUID) -> WorkspaceDTO? {
    guard let worktree = viewedWorktree(projectID: projectID, clientID: clientID) else {
      return nil
    }
    return workspaceDTO(projectID: projectID, worktree: worktree)
  }

  /// The worktree a client is currently viewing: its explicit per-client
  /// selection when set, else the repository's default (global active worktree,
  /// then primary, then first) so a first load — before any `selectWorktree` —
  /// still shows something sensible.
  func viewedWorktree(projectID: UUID, clientID: UUID) -> Worktree? {
    guard let repository = repository(for: projectID) else { return nil }
    if let worktreeID = clientViewedWorktree[clientID]?[repository.id],
      let worktree = repository.worktrees[id: worktreeID]
    {
      return worktree
    }
    return activeWorktree(in: repository)
      ?? repository.worktrees.first(where: Self.isPrimaryWorktree)
      ?? repository.worktrees.first
  }

  /// Builds the workspace snapshot for a specific worktree. When the worktree
  /// has no live terminal state (never opened / cold), returns an EMPTY tab
  /// area — the client sees the selected worktree and can materialize it by
  /// creating a terminal (`createTab`), rather than being force-fallen-back to
  /// another worktree.
  func workspaceDTO(projectID: UUID, worktree: Worktree) -> WorkspaceDTO {
    let areaID = Self.areaWireID(for: worktree.id)
    // Flatten every live surface across the worktree's tabs (tab order, then
    // split-tree leaf order) into one muxy tab per surface.
    var tabs: [TabDTO] = []
    var activeTabID: UUID?
    if let layout = terminalManager.layoutState(for: worktree.id)?.layout {
      // One content per tab since #786, so a Supacode tab maps 1:1 onto a muxy
      // tab; splits are panes and flatten into the same list in pane order.
      for pane in layout.panes {
        for tab in pane.tabs {
          let surfaceID = tab.content.id.rawValue
          tabs.append(
            TabDTO(
              id: surfaceID,
              kind: .terminal,
              title: tab.customTitle ?? tab.title,
              isPinned: false,
              paneID: surfaceID
            )
          )
        }
      }
      activeTabID = layout.focusedPaneID
        .flatMap { layout.panes[id: $0]?.selectedTab?.content.id.rawValue }
    }
    let area = TabAreaDTO(
      id: areaID,
      projectPath: worktree.workingDirectory.path(percentEncoded: false),
      tabs: tabs,
      activeTabID: activeTabID
    )
    return WorkspaceDTO(
      projectID: projectID,
      worktreeID: Self.wireID(for: worktree.id),
      focusedAreaID: areaID,
      root: .tabArea(area)
    )
  }

  // MARK: - Tabs / areas.

  func createTab(projectID: UUID, areaID: UUID?, kind: TabKindDTO, clientID: UUID) -> TabDTO? {
    // Supacode has no VCS / webview / browser tabs; only terminal tabs exist.
    guard kind == .terminal else { return nil }
    guard let worktree = viewedWorktree(projectID: projectID, clientID: clientID) else {
      return nil
    }
    // Create-on-demand: `host(for:)` materializes a cold worktree (never opened
    // on the Mac) — an explicit "new terminal" action legitimately spawns the
    // surface, unlike mere navigation. The setup-script bootstrap stays skipped
    // on the remote path (matches the prior remote createTab behavior).
    _ = terminalManager.host(for: worktree)
    guard let surfaceID = terminalManager.createTabForRemote(in: worktree) else { return nil }
    let created = terminalManager.layoutState(for: worktree.id)?.layout
      .tab(containingContent: ContentID(rawValue: surfaceID))?.tab
    let title = created.flatMap { $0.customTitle ?? $0.title } ?? worktree.name
    pushWorkspace(projectID: projectID, clientID: clientID)
    return TabDTO(id: surfaceID, kind: .terminal, title: title, isPinned: false, paneID: surfaceID)
  }

  func closeTab(projectID: UUID, areaID: UUID, tabID: UUID) {
    // Wire tab id == surface UUID: closing the muxy tab closes that surface
    // (the Supacode tab itself closes when its last surface goes).
    guard let (worktreeID, _) = terminalManager.surfaceView(id: tabID) else { return }
    terminalManager.sendLayout(
      worktreeID, .contentRequestedClose(content: ContentID(rawValue: tabID), scope: .tab))
  }

  func selectTab(projectID: UUID, areaID: UUID, tabID: UUID) {
    // Approximation: selecting a muxy tab focuses the corresponding surface
    // (which also selects its owning Supacode tab).
    guard let (worktreeID, view) = terminalManager.surfaceView(id: tabID),
      let owningTab = terminalManager.tabID(forWorktreeID: worktreeID, surfaceID: tabID)
    else { return }
    terminalManager.sendLayout(worktreeID, .wakeTab(id: owningTab))
    terminalManager.sendLayout(worktreeID, .selectTab(id: owningTab))
    view.requestFocus()
  }

  func splitArea(
    projectID: UUID, areaID: UUID, direction: SplitDirectionDTO, position: SplitPositionDTO
  ) {
    guard let repository = repository(for: projectID),
      let worktree = activeWorktree(in: repository),
      let layout = terminalManager.layoutState(for: worktree.id)?.layout,
      let focusedPaneID = layout.focusedPaneID ?? layout.panes.first?.id,
      let selectedTab = layout.panes[id: focusedPaneID]?.selectedTab
    else { return }
    // horizontal -> new pane to the right, vertical -> new pane below.
    // `position` (first/second) is ignored: Supacode always inserts the new
    // surface after the target (muxy "second"), which is the natural reading.
    terminalManager.handleCommand(
      .splitSurface(
        worktree,
        tabID: selectedTab.id,
        surfaceID: selectedTab.content.id.rawValue,
        direction: direction == .horizontal ? .horizontal : .vertical,
        input: nil
      )
    )
  }

  func closeArea(projectID: UUID, areaID: UUID) {
    // Approximation: Supacode has exactly one synthetic area per worktree and
    // it cannot be closed; deliberately a no-op.
  }

  func focusArea(projectID: UUID, areaID: UUID) {
    // Approximation: focusing the single synthetic area focuses the active
    // surface of the selected tab.
    guard let repository = repository(for: projectID),
      let worktree = activeWorktree(in: repository),
      let host = terminalManager.hostIfExists(for: worktree.id)
    else { return }
    host.focusSelectedTab()
  }

  // MARK: - Misc.

  func getProjectLogo(projectID: UUID) -> ProjectLogoDTO? {
    // GitHub owner avatar cached by `RemoteProjectLogoCache`; nil (server
    // replies 404) until the fetch lands — matching Muxy's on-demand model.
    guard let repository = repository(for: projectID),
      let data = logoCache.pngData(for: repository.id)
    else { return nil }
    return ProjectLogoDTO(projectID: projectID, pngData: data.base64EncodedString())
  }

  // The protocol requirement is async; this implementation has nothing to await.
  // swiftlint:disable async_without_await
  func extensionRequest(
    extension extensionID: String,
    action: String,
    payload: MuxyJSON,
    clientID: UUID
  ) async -> Result<MuxyJSON, MuxyError> {
    // Supacode has no muxy extension host.
    .failure(.notFound)
  }
  // swiftlint:enable async_without_await
}
