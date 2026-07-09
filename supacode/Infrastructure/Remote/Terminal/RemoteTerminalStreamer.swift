// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
// Adapted for Supacode: the PTY data callback is attached lazily on pane
// takeover and detached on release/disconnect instead of being registered at
// surface creation time (Supacode's surface-creation code is untouched).

import Foundation
import GhosttyKit
import SupacodeSettingsShared

/// Forwards raw PTY output of remotely-owned panes to the owning client.
///
/// Ghostty invokes the registered C data callback on its termio thread with
/// every raw byte chunk read from the PTY; the callback hops to the main actor
/// and sends the bytes to the pane's owner as a `terminalOutput` event.
///
/// Lifecycle: the future server delegate calls `attach(paneID:)` when a client
/// takes over a pane (after ownership is assigned in `PaneOwnershipStore`) and
/// `detach(paneID:)` when the pane is released to the Mac or the owning client
/// disconnects. Tokens (not object pointers) are used as callback userdata so
/// a late callback for a detached pane resolves to nothing instead of dangling.
@MainActor
final class RemoteTerminalStreamer {
  static let shared = RemoteTerminalStreamer()
  private static let logger = SupaLogger("RemoteTerminalStreamer")

  weak var server: MuxyRemoteServer?

  private var paneByToken: [Int: UUID] = [:]
  private var tokenByPane: [UUID: Int] = [:]
  private var nextToken: Int = 1

  private init() {}

  /// Registers the PTY data callback on the pane's live surface. Idempotent:
  /// a pane that is already streaming keeps its existing token.
  func attach(paneID: UUID) {
    if tokenByPane[paneID] != nil { return }
    guard let view = RemoteSurfaceLocator.surfaceView(for: paneID),
      let surface = view.surface
    else {
      Self.logger.warning("attach: no live surface for pane \(paneID)")
      return
    }
    let token = nextToken
    nextToken += 1
    tokenByPane[paneID] = token
    paneByToken[token] = paneID
    ghostty_surface_set_data_callback(
      surface,
      ptyDataCallback,
      UnsafeMutableRawPointer(bitPattern: UInt(token))
    )
  }

  /// Clears the PTY data callback and forgets the pane's token. Safe to call
  /// when the surface is already gone; the token mapping is dropped either
  /// way so a late in-flight callback resolves to nothing.
  func detach(paneID: UUID) {
    if let view = RemoteSurfaceLocator.surfaceView(for: paneID),
      let surface = view.surface
    {
      ghostty_surface_set_data_callback(surface, nil, nil)
    }
    if let token = tokenByPane.removeValue(forKey: paneID) {
      paneByToken.removeValue(forKey: token)
    }
  }

  fileprivate func pane(for token: Int) -> UUID? {
    paneByToken[token]
  }

  fileprivate func forward(paneID: UUID, bytes: Data) {
    guard let clientID = PaneOwnershipStore.shared.remoteOwner(for: paneID) else { return }
    let event = MuxyEvent(
      event: .terminalOutput,
      data: .terminalOutput(TerminalOutputEventDTO(paneID: paneID, bytes: bytes))
    )
    server?.send(event, to: clientID)
  }
}

/// Ghostty calls this on its termio thread; copy the bytes immediately and
/// hop to the main actor before touching any streamer state.
private nonisolated let ptyDataCallback:
  @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, UInt) -> Void = { userdata, ptr, len in
    guard let userdata,
      let ptr,
      len > 0
    else { return }
    let token = Int(bitPattern: userdata)
    let bytes = Data(bytes: ptr, count: Int(len))
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard let paneID = RemoteTerminalStreamer.shared.pane(for: token) else { return }
        RemoteTerminalStreamer.shared.forward(paneID: paneID, bytes: bytes)
      }
    }
  }
