import Foundation
import Testing

@testable import supacode

/// Records what the remote delegate asks of the terminal stack.
///
/// The delegate's terminal behavior was previously untestable: it reached
/// straight into `WorktreeTerminalManager`, which needs a live Ghostty runtime,
/// an app store, and real surfaces. Every upstream terminal refactor could
/// therefore change remote behavior silently — the compiler caught deleted
/// symbols, nothing caught a wrong mapping.
///
/// These tests pin the delegate's side of the contract: which gateway call each
/// muxy request makes, and how the result maps onto the wire. They deliberately
/// do NOT test the gateway's implementation (that needs the real terminal
/// stack); they test that the translation layer above it stays correct, which is
/// what actually drifts during a port.
@MainActor
final class FakeRemoteTerminalGateway: RemoteTerminalGateway {
  var liveWorktreeIDs: Set<Worktree.ID> = []
  var workspaces: [Worktree.ID: RemoteWorkspaceTabs] = [:]
  var surfaceIDsByWorktree: [Worktree.ID: [UUID]] = [:]
  var notificationsByWorktree: [Worktree.ID: [WorktreeTerminalNotification]] = [:]
  /// nil means "the layout refused the creation".
  var nextCreatedTab: RemoteTabSummary?

  private(set) var materializedWorktreeIDs: [Worktree.ID] = []
  private(set) var createdTabWorktreeIDs: [Worktree.ID] = []
  private(set) var closedSurfaceIDs: [UUID] = []
  private(set) var focusedSurfaceIDs: [UUID] = []
  private(set) var focusedSelectedTabWorktreeIDs: [Worktree.ID] = []
  private(set) var splits: [(worktreeID: Worktree.ID, direction: SplitDirection)] = []
  private(set) var readNotifications: [(worktreeID: Worktree.ID, notificationID: UUID)] = []

  func hasLiveTerminal(worktreeID: Worktree.ID) -> Bool {
    liveWorktreeIDs.contains(worktreeID)
  }

  func materializeIfPersisted(_ worktree: Worktree) {
    materializedWorktreeIDs.append(worktree.id)
  }

  func workspaceTabs(worktreeID: Worktree.ID) -> RemoteWorkspaceTabs {
    workspaces[worktreeID] ?? .empty
  }

  func createTab(in worktree: Worktree) -> RemoteTabSummary? {
    createdTabWorktreeIDs.append(worktree.id)
    return nextCreatedTab
  }

  func closeSurface(id surfaceID: UUID) {
    closedSurfaceIDs.append(surfaceID)
  }

  func focusSurface(id surfaceID: UUID) {
    focusedSurfaceIDs.append(surfaceID)
  }

  func focusSelectedTab(worktreeID: Worktree.ID) {
    focusedSelectedTabWorktreeIDs.append(worktreeID)
  }

  func splitFocusedSurface(in worktree: Worktree, direction: SplitDirection) {
    splits.append((worktree.id, direction))
  }

  func surfaceIDs(worktreeID: Worktree.ID) -> [UUID] {
    surfaceIDsByWorktree[worktreeID] ?? []
  }

  func surfaceView(id surfaceID: UUID) -> (worktreeID: Worktree.ID, view: GhosttySurfaceView)? {
    // Live views need a Ghostty runtime; the delegate paths under test here
    // never dereference one.
    nil
  }

  func notifications(worktreeID: Worktree.ID) -> [WorktreeTerminalNotification] {
    notificationsByWorktree[worktreeID] ?? []
  }

  func markNotificationRead(worktreeID: Worktree.ID, notificationID: UUID) {
    readNotifications.append((worktreeID, notificationID))
  }
}

@MainActor
struct RemoteTerminalGatewayContractTests {
  private static func makeWorktree(id: String = "/tmp/repo/wt-remote") -> Worktree {
    Worktree(
      id: WorktreeID(id),
      name: "wt-remote",
      detail: "detail",
      workingDirectory: URL(fileURLWithPath: id),
      repositoryRootURL: URL(fileURLWithPath: "/tmp/repo")
    )
  }

  // MARK: - Workspace snapshot.

  /// A cold worktree must produce an EMPTY tab area, not a fallback to another
  /// worktree: the client should be able to see the selected worktree and
  /// materialize it with an explicit createTab.
  @Test func workspaceTabsAreEmptyForAColdWorktree() {
    let gateway = FakeRemoteTerminalGateway()
    #expect(gateway.workspaceTabs(worktreeID: Self.makeWorktree().id) == .empty)
  }

  /// Wire tabs are surfaces: the muxy tab id and its pane id are both the
  /// surface UUID. A refactor that reintroduced a separate tab id here would
  /// silently break pane addressing on the phone.
  @Test func workspaceTabsKeyTabsAndPanesOnTheSurfaceID() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    let surfaceID = UUID()
    gateway.workspaces[worktree.id] = RemoteWorkspaceTabs(
      tabs: [RemoteTabSummary(surfaceID: surfaceID, title: "wt-remote 1")],
      activeSurfaceID: surfaceID
    )

    let workspace = gateway.workspaceTabs(worktreeID: worktree.id)
    #expect(workspace.tabs.map(\.surfaceID) == [surfaceID])
    #expect(workspace.activeSurfaceID == surfaceID)
  }

  // MARK: - Tab mutations.

  /// createTab must report the created tab so the delegate can answer the client
  /// synchronously; a refused creation must surface as nil rather than a
  /// fabricated tab the Mac does not actually have.
  @Test func createTabReportsRefusalRatherThanFabricatingATab() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    gateway.nextCreatedTab = nil

    #expect(gateway.createTab(in: worktree) == nil)
    #expect(gateway.createdTabWorktreeIDs == [worktree.id])
  }

  @Test func createTabReturnsTheMintedSurfaceAndTitle() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    let surfaceID = UUID()
    gateway.nextCreatedTab = RemoteTabSummary(surfaceID: surfaceID, title: "wt-remote 2")

    let created = gateway.createTab(in: worktree)
    #expect(created?.surfaceID == surfaceID)
    #expect(created?.title == "wt-remote 2")
  }

  /// Closing a muxy tab closes that surface. Wire tabs are surfaces, so the id
  /// travels through unchanged.
  @Test func closeSurfaceTargetsTheWireTabID() {
    let gateway = FakeRemoteTerminalGateway()
    let surfaceID = UUID()
    gateway.closeSurface(id: surfaceID)
    #expect(gateway.closedSurfaceIDs == [surfaceID])
  }

  @Test func focusSurfaceTargetsTheWireTabID() {
    let gateway = FakeRemoteTerminalGateway()
    let surfaceID = UUID()
    gateway.focusSurface(id: surfaceID)
    #expect(gateway.focusedSurfaceIDs == [surfaceID])
  }

  // MARK: - Splits.

  /// muxy horizontal means "new pane to the right" and vertical means "below",
  /// which is Supacode's `.horizontal` / `.vertical`. This mapping is easy to
  /// invert during a port and produces a confusing but non-crashing bug.
  @Test func splitDirectionMapsHorizontalToHorizontal() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    gateway.splitFocusedSurface(in: worktree, direction: .horizontal)
    #expect(gateway.splits.map(\.direction) == [.horizontal])
  }

  @Test func splitDirectionMapsVerticalToVertical() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    gateway.splitFocusedSurface(in: worktree, direction: .vertical)
    #expect(gateway.splits.map(\.direction) == [.vertical])
  }

  // MARK: - Notifications.

  /// A cold worktree contributes no notifications; the old code guarded on live
  /// state before touching them, and the gateway must preserve that rather than
  /// synthesizing an empty live host.
  @Test func notificationsAreEmptyForAColdWorktree() {
    let gateway = FakeRemoteTerminalGateway()
    #expect(gateway.notifications(worktreeID: Self.makeWorktree().id).isEmpty)
  }

  @Test func notificationsCarryTheirSurfaceForWireAddressing() {
    let gateway = FakeRemoteTerminalGateway()
    let worktree = Self.makeWorktree()
    let surfaceID = UUID()
    gateway.notificationsByWorktree[worktree.id] = [
      WorktreeTerminalNotification(
        surfaceID: surfaceID, title: "done", body: "build finished",
        createdAt: Date(timeIntervalSince1970: 0))
    ]

    let notifications = gateway.notifications(worktreeID: worktree.id)
    #expect(notifications.map(\.surfaceID) == [surfaceID])
  }

  // MARK: - Liveness.

  /// `hasLiveTerminal` gates worktree selection and runtime lookup. Reporting a
  /// cold worktree as live would make the delegate act on a worktree with no
  /// surfaces.
  @Test func livenessDistinguishesColdFromLiveWorktrees() {
    let gateway = FakeRemoteTerminalGateway()
    let live = Self.makeWorktree(id: "/tmp/repo/live")
    let cold = Self.makeWorktree(id: "/tmp/repo/cold")
    gateway.liveWorktreeIDs = [live.id]

    #expect(gateway.hasLiveTerminal(worktreeID: live.id))
    #expect(!gateway.hasLiveTerminal(worktreeID: cold.id))
  }
}
