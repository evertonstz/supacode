import Foundation
import IdentifiedCollections

/// Maps remote intent onto the terminal stack's current shape.
///
/// This is the fork's blast radius for upstream terminal refactors: when the
/// pane/tab/content model changes, this file is what stops compiling, and fixing
/// it is the port. Nothing in `Infrastructure/Remote/` above the gateway should
/// need to change.
///
/// Mutations deliberately route through `handleCommand` and `sendLayout` — the
/// same entry points the CLI drives — rather than reaching into layout state
/// directly. Reading how `handleCommand` implements a terminal operation is the
/// fastest way to re-derive any method here after a refactor.
extension WorktreeTerminalManager: RemoteTerminalGateway {
  func hasLiveTerminal(worktreeID: Worktree.ID) -> Bool {
    hostIfExists(for: worktreeID) != nil
  }

  func materializeIfPersisted(_ worktree: Worktree) {
    // Persisted layouts are all hydrated into the store at launch, so a cold
    // worktree with saved tabs is one with panes but no host. A truly-new
    // worktree has no panes and stays cold.
    guard hostIfExists(for: worktree.id) == nil,
      layoutState(for: worktree.id)?.layout.panes.isEmpty == false
    else { return }
    // Building the host attaches the hydrated layout and wakes its surfaces.
    _ = host(for: worktree)
  }

  func workspaceTabs(worktreeID: Worktree.ID) -> RemoteWorkspaceTabs {
    guard let layout = layoutState(for: worktreeID)?.layout else { return .empty }
    // One content per tab since #786, so a Supacode tab maps 1:1 onto a muxy
    // tab; splits are panes and flatten into the same list in pane order.
    // Titles resolve through `TabTitle`, not `tab.title`: since upstream moved
    // the live reported title onto the content's observable chrome, the layout
    // only carries the creation-time name until a teardown commits the report
    // back. Reading the chrome also arms the delegate's observation tracking, so
    // an agent renaming its tab still re-broadcasts the workspace to the phone.
    let tabs = layout.panes.flatMap { pane in
      pane.tabs.map { tab in
        RemoteTabSummary(
          surfaceID: tab.content.id.rawValue,
          title: TabTitle.resolved(for: tab, runtime: ContentRuntime.liveValue)
        )
      }
    }
    let active = layout.focusedPaneID
      .flatMap { layout.panes[id: $0]?.selectedTab?.content.id.rawValue }
    return RemoteWorkspaceTabs(tabs: tabs, activeSurfaceID: active)
  }

  func createTab(in worktree: Worktree) -> RemoteTabSummary? {
    // Materializes a cold worktree. The setup-script bootstrap stays skipped on
    // the remote path, matching the original remote createTab behavior.
    _ = host(for: worktree)
    guard let surfaceID = createTabForRemote(in: worktree) else { return nil }
    let created = layoutState(for: worktree.id)?.layout
      .tab(containingContent: ContentID(rawValue: surfaceID))?.tab
    return RemoteTabSummary(
      surfaceID: surfaceID,
      title: created.map { TabTitle.resolved(for: $0, runtime: ContentRuntime.liveValue) }
        ?? worktree.name
    )
  }

  func closeSurface(id surfaceID: UUID) {
    // Resolved by identity: clients enumerate hibernated tabs too, so closing
    // one must work without a live renderer.
    guard let worktreeID = worktreeID(hostingSurface: surfaceID) else { return }
    sendLayout(
      worktreeID, .contentRequestedClose(content: ContentID(rawValue: surfaceID), scope: .tab))
  }

  func focusSurface(id surfaceID: UUID) {
    // Also by identity, and for a sharper reason: waking a hibernated tab is the
    // whole point of `.wakeTab`, so gating on a live view would make this
    // unreachable for exactly the tabs that need it. The view may not exist yet;
    // focus whatever the wake produced.
    guard let worktreeID = worktreeID(hostingSurface: surfaceID),
      let owningTab = tabID(forWorktreeID: worktreeID, surfaceID: surfaceID)
    else { return }
    sendLayout(worktreeID, .wakeTab(id: owningTab))
    sendLayout(worktreeID, .selectTab(id: owningTab))
    hostIfExists(for: worktreeID)?.liveSurface(surfaceID)?.requestFocus()
  }

  func focusSelectedTab(worktreeID: Worktree.ID) {
    hostIfExists(for: worktreeID)?.focusSelectedTab()
  }

  func splitFocusedSurface(in worktree: Worktree, direction: SplitDirection) {
    guard let layout = layoutState(for: worktree.id)?.layout,
      let focusedPaneID = layout.focusedPaneID ?? layout.panes.first?.id,
      let selectedTab = layout.panes[id: focusedPaneID]?.selectedTab
    else { return }
    handleCommand(
      .splitSurface(
        worktree,
        tabID: selectedTab.id,
        surfaceID: selectedTab.content.id.rawValue,
        direction: direction,
        input: nil
      )
    )
  }

  func surfaceIDs(worktreeID: Worktree.ID) -> [UUID] {
    surfaceIDs(forWorktreeID: worktreeID)
  }

  func notifications(worktreeID: Worktree.ID) -> [WorktreeTerminalNotification] {
    hostIfExists(for: worktreeID)?.notifications ?? []
  }
}
