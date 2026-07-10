// Supacode-specific glue for the Muxy-protocol remote server (not ported from
// Muxy; the auth / pane-ownership flow mirrors Muxy's RemoteServerDelegate,
// MIT License, Copyright (c) 2026 Muxy).
//
// Terminal control, pane takeover / release, device auth and pairing, client
// themes, and client lifecycle. All pane-level I/O funnels through
// `RemoteTerminalControl` / `RemoteSurfaceLocator`; ownership gating lives
// here, matching Muxy's delegate.

import Foundation
import IdentifiedCollections
import SupacodeSettingsShared

extension SupacodeRemoteServerDelegate {
  // MARK: - Terminal I/O (ownership-gated).

  func sendTerminalInput(paneID: UUID, bytes: Data, clientID: UUID) {
    guard PaneOwnershipStore.shared.isOwnedBy(clientID: clientID, paneID: paneID) else { return }
    RemoteTerminalControl.sendRawInput(paneID: paneID, bytes: bytes)
  }

  func resizeTerminal(paneID: UUID, cols: UInt32, rows: UInt32, clientID: UUID) {
    guard PaneOwnershipStore.shared.isOwnedBy(clientID: clientID, paneID: paneID) else { return }
    RemoteTerminalControl.resize(paneID: paneID, cols: cols, rows: rows)
  }

  func scrollTerminal(paneID: UUID, deltaX: Double, deltaY: Double, precise: Bool, clientID: UUID) {
    guard PaneOwnershipStore.shared.isOwnedBy(clientID: clientID, paneID: paneID) else { return }
    RemoteTerminalControl.scroll(paneID: paneID, deltaX: deltaX, deltaY: deltaY, precise: precise)
  }

  func getTerminalContent(paneID: UUID) -> TerminalCellsDTO? {
    RemoteTerminalControl.readCells(paneID: paneID)
  }

  // MARK: - Pane takeover / release.

  func takeOverPane(paneID: UUID, clientID: UUID, cols: UInt32, rows: UInt32) {
    guard RemoteSurfaceLocator.surfaceView(for: paneID) != nil else {
      Self.logger.warning("takeOverPane: no live surface for pane \(paneID)")
      return
    }
    // Snapshot BEFORE assigning ownership so the repaint reflects the state
    // the Mac last rendered (assignment may start diverting output).
    let snapshotBytes = RemoteTerminalControl.readCells(paneID: paneID)
      .map(RemoteTerminalSnapshotBuilder.buildBytes(from:))
    // `assign` fires `onOwnershipChanged`, which applies the taking client's
    // stored theme (see the delegate's init). No explicit apply here to avoid
    // recoloring the surface twice.
    PaneOwnershipStore.shared.assign(paneID: paneID, to: clientID)
    RemoteTerminalStreamer.shared.attach(paneID: paneID)
    // Pin the client's viewed worktree to the one hosting this pane, so a Mac
    // (or other client) worktree switch can't drag this client off the pane it
    // is now controlling.
    if let worktreeID = RemoteSurfaceLocator.worktreeID(for: paneID),
      let repository = repositories.first(where: { $0.worktrees[id: worktreeID] != nil })
    {
      setViewedWorktree(worktreeID, repositoryID: repository.id, clientID: clientID)
    }
    if let snapshotBytes, !snapshotBytes.isEmpty {
      let dto = TerminalOutputEventDTO(paneID: paneID, bytes: snapshotBytes)
      server?.send(MuxyEvent(event: .terminalSnapshot, data: .terminalSnapshot(dto)), to: clientID)
    }
    RemoteTerminalControl.resize(paneID: paneID, cols: cols, rows: rows)
  }

  func releasePane(paneID: UUID, clientID: UUID) {
    guard PaneOwnershipStore.shared.isOwnedBy(clientID: clientID, paneID: paneID) else { return }
    RemoteTerminalStreamer.shared.detach(paneID: paneID)
    // Revert the surface to the Mac's base theme; `releaseToMac` also triggers
    // the ownership callback which reverts, but keeping it here makes the
    // release path self-contained.
    revertClientTheme(paneID: paneID)
    // The ownership-changed callback (init) also detaches on release; the
    // explicit detach above just keeps this path self-contained.
    PaneOwnershipStore.shared.releaseToMac(paneID: paneID)
  }

  func getPaneOwner(paneID: UUID) -> PaneOwnerDTO? {
    PaneOwnershipStore.shared.owner(for: paneID)
  }

  // MARK: - Devices / auth / pairing (ported verbatim from Muxy).

  func registerDevice(clientID: UUID, name: String) {
    PaneOwnershipStore.shared.registerDevice(clientID: clientID, name: name)
  }

  func authenticateDevice(deviceID: UUID, token: String, name: String) -> DeviceAuthDecision {
    guard ApprovedDevicesStore.shared.devices.contains(where: { $0.id == deviceID }) else {
      return .unknown
    }
    guard let device = ApprovedDevicesStore.shared.validate(deviceID: deviceID, token: token) else {
      return .denied
    }
    if device.name != name {
      ApprovedDevicesStore.shared.rename(deviceID: deviceID, to: name)
    }
    ApprovedDevicesStore.shared.touch(deviceID: deviceID)
    return .approved(deviceName: name)
  }

  func requestPairing(deviceID: UUID, token: String, name: String) async -> DeviceAuthDecision {
    if ApprovedDevicesStore.shared.devices.contains(where: { $0.id == deviceID }) {
      return .denied
    }
    let approved = await PairingRequestCoordinator.shared.requestApproval(
      deviceID: deviceID,
      deviceName: name,
      token: token
    )
    guard approved else { return .denied }
    return .approved(deviceName: name)
  }

  func getDeviceTheme() -> DeviceThemeEventDTO? {
    // The Mac's current terminal colors, read from any live surface's runtime
    // (all surfaces share one runtime / base config). Mirrors Muxy's
    // `ThemeService.currentThemeColors()`.
    guard let runtime = anyLiveRuntime(),
      let colors = runtime.deviceThemeColors()
    else { return nil }
    return DeviceThemeEventDTO(
      fg: colors.foreground,
      bg: colors.background,
      palette: colors.palette.isEmpty ? nil : colors.palette
    )
  }

  // MARK: - Client theme / lifecycle.

  func setClientTheme(_ theme: ClientThemeDTO?, clientID: UUID) {
    ClientThemeStore.shared.setTheme(theme, for: clientID)
    // Recolor every pane this client owns with the (capped) stored theme, so a
    // theme update mid-session takes effect immediately. Muxy mirrors this.
    let stored = ClientThemeStore.shared.theme(for: clientID)
    for paneID in PaneOwnershipStore.shared.panes(ownedBy: clientID) {
      if let stored {
        applyClientTheme(stored, paneID: paneID)
      } else {
        revertClientTheme(paneID: paneID)
      }
    }
  }

  func clientDisconnected(clientID: UUID) {
    // Detach streaming AND revert theming for every pane the client owned
    // BEFORE releasing: releaseAll's ownership callback also detaches / reverts
    // per pane, but grabbing the list up front keeps teardown correct even if
    // callbacks change.
    for paneID in PaneOwnershipStore.shared.panes(ownedBy: clientID) {
      RemoteTerminalStreamer.shared.detach(paneID: paneID)
      revertClientTheme(paneID: paneID)
    }
    PaneOwnershipStore.shared.releaseAll(clientID: clientID)
    ClientThemeStore.shared.clear(for: clientID)
    // Forget the client's per-client worktree view so a reconnect starts clean.
    clientViewedWorktree.removeValue(forKey: clientID)
  }

  // MARK: - Client theme helpers.

  /// Recolors `paneID`'s surface for its new owner: the remote client's stored
  /// theme when a client takes over, the Mac's base theme when it returns.
  /// Mirrors Muxy's `applyOwnerTheme`.
  func applyOwnerTheme(paneID: UUID, owner: PaneOwnerDTO) {
    if case .remote(let clientID, _) = owner,
      let theme = ClientThemeStore.shared.theme(for: clientID)
    {
      applyClientTheme(theme, paneID: paneID)
    } else {
      revertClientTheme(paneID: paneID)
    }
  }

  /// Applies `theme` to the live surface for `paneID`, if it resolves.
  func applyClientTheme(_ theme: ClientThemeDTO, paneID: UUID) {
    guard let view = RemoteSurfaceLocator.surfaceView(for: paneID),
      let surface = view.surface
    else { return }
    ClientThemeApplier.apply(theme, to: surface, runtime: view.ghosttyRuntime)
  }

  /// Reverts the live surface for `paneID` back to the Mac's base theme.
  func revertClientTheme(paneID: UUID) {
    guard let view = RemoteSurfaceLocator.surfaceView(for: paneID),
      let surface = view.surface
    else { return }
    ClientThemeApplier.revert(surface, runtime: view.ghosttyRuntime)
  }

  /// The `GhosttyRuntime` backing any currently live remote-visible surface.
  /// All surfaces share one runtime, so any live surface's runtime is
  /// representative of the Mac's base config.
  func anyLiveRuntime() -> GhosttyRuntime? {
    for repository in repositories {
      for worktree in repository.worktrees {
        guard let state = terminalManager.stateIfExists(for: worktree.id) else { continue }
        for tab in state.tabManager.tabs {
          for surfaceID in state.surfaceIDs(inTab: tab.id) {
            if let view = RemoteSurfaceLocator.surfaceView(for: surfaceID) {
              return view.ghosttyRuntime
            }
          }
        }
      }
    }
    return nil
  }
}
