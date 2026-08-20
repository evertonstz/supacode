import Foundation

/// A muxy tab as the client sees it: the wire keys panes and tabs by surface
/// UUID, which is the content id on the Mac side.
nonisolated struct RemoteTabSummary: Equatable, Sendable {
  let surfaceID: UUID
  let title: String
}

/// The worktree's tab area for one client snapshot.
nonisolated struct RemoteWorkspaceTabs: Equatable, Sendable {
  var tabs: [RemoteTabSummary] = []
  var activeSurfaceID: UUID?

  static let empty = RemoteWorkspaceTabs()
}

/// Everything the muxy remote layer needs from Supacode's terminal stack,
/// expressed as remote intent rather than as the terminal's current internals.
///
/// This exists because upstream reshapes the terminal layer periodically (the
/// #786 pane/content rework dissolved `WorktreeTerminalState` outright), and the
/// remote delegate used to reach straight into whatever types were there. Every
/// such refactor broke the delegate in a dozen places at once, with no test able
/// to catch a behavioral break — only the compiler noticing deleted symbols.
///
/// Naming these operations after what a paired phone asks for means an upstream
/// refactor lands in exactly one place: `WorktreeTerminalManager`'s conformance.
/// The delegate and its tests keep working against the same vocabulary, so the
/// port becomes "make the adapter compile again" instead of an archaeology dig.
///
/// When upstream changes the terminal model, prefer re-implementing these
/// methods over widening the protocol: a new requirement here means the remote
/// layer learned a new dependency on terminal internals, which is the drift this
/// seam exists to prevent.
@MainActor
protocol RemoteTerminalGateway: AnyObject {
  // MARK: Worktree lifecycle.

  /// Whether the worktree has live terminal state (has been opened on the Mac).
  func hasLiveTerminal(worktreeID: Worktree.ID) -> Bool

  /// Wakes a worktree that has saved tabs on disk but no live state, so a client
  /// viewing it sees them. A worktree with no persisted layout stays cold, which
  /// is what keeps mere navigation from spawning a shell.
  func materializeIfPersisted(_ worktree: Worktree)

  // MARK: Tabs.

  /// The worktree's tabs flattened for the wire, in pane then tab order.
  func workspaceTabs(worktreeID: Worktree.ID) -> RemoteWorkspaceTabs

  /// Creates a terminal tab and returns it, or nil when the layout refused.
  /// Materializes a cold worktree: an explicit "new terminal" legitimately
  /// spawns a surface, unlike navigation.
  func createTab(in worktree: Worktree) -> RemoteTabSummary?

  /// Closes the surface's owning tab. Wire tabs are surfaces.
  func closeSurface(id surfaceID: UUID)

  /// Selects and focuses the surface, waking its tab if dormant.
  func focusSurface(id surfaceID: UUID)

  /// Focuses the worktree's currently selected tab.
  func focusSelectedTab(worktreeID: Worktree.ID)

  /// Splits the worktree's focused surface.
  func splitFocusedSurface(in worktree: Worktree, direction: SplitDirection)

  // MARK: Surfaces.

  /// Every surface id in the worktree, across all tabs.
  func surfaceIDs(worktreeID: Worktree.ID) -> [UUID]

  /// The worktree hosting this surface, with its live view.
  func surfaceView(id surfaceID: UUID) -> (worktreeID: Worktree.ID, view: GhosttySurfaceView)?

  // MARK: Notifications.

  /// The worktree's notifications, or empty when it has no live state.
  func notifications(worktreeID: Worktree.ID) -> [WorktreeTerminalNotification]

  func markNotificationRead(worktreeID: Worktree.ID, notificationID: UUID)
}
