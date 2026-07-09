// Supacode-specific glue for the Muxy-protocol remote server (not ported from
// Muxy; the auth / pane-ownership flow mirrors Muxy's RemoteServerDelegate,
// MIT License, Copyright (c) 2026 Muxy).
//
// Terminal control, pane takeover / release, device auth and pairing, client
// themes, and client lifecycle. All pane-level I/O funnels through
// `RemoteTerminalControl` / `RemoteSurfaceLocator`; ownership gating lives
// here, matching Muxy's delegate.

import Foundation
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
    PaneOwnershipStore.shared.assign(paneID: paneID, to: clientID)
    RemoteTerminalStreamer.shared.attach(paneID: paneID)
    if let snapshotBytes, !snapshotBytes.isEmpty {
      let dto = TerminalOutputEventDTO(paneID: paneID, bytes: snapshotBytes)
      server?.send(MuxyEvent(event: .terminalSnapshot, data: .terminalSnapshot(dto)), to: clientID)
    }
    RemoteTerminalControl.resize(paneID: paneID, cols: cols, rows: rows)
  }

  func releasePane(paneID: UUID, clientID: UUID) {
    guard PaneOwnershipStore.shared.isOwnedBy(clientID: clientID, paneID: paneID) else { return }
    RemoteTerminalStreamer.shared.detach(paneID: paneID)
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
    // v1: Supacode does not export its terminal theme to remote clients.
    nil
  }

  // MARK: - Client theme / lifecycle.

  func setClientTheme(_ theme: ClientThemeDTO?, clientID: UUID) {
    // Storage only: Supacode does not recolor a taken-over surface with the
    // remote client's theme (Muxy does); the snapshot carries absolute SGR
    // colors, so the remote render is still faithful.
    ClientThemeStore.shared.setTheme(theme, for: clientID)
  }

  func clientDisconnected(clientID: UUID) {
    // Detach streaming for every pane the client owned BEFORE releasing:
    // releaseAll's ownership callback also detaches per pane, but grabbing
    // the list up front keeps teardown correct even if callbacks change.
    for paneID in PaneOwnershipStore.shared.panes(ownedBy: clientID) {
      RemoteTerminalStreamer.shared.detach(paneID: paneID)
    }
    PaneOwnershipStore.shared.releaseAll(clientID: clientID)
    ClientThemeStore.shared.clear(for: clientID)
  }
}
