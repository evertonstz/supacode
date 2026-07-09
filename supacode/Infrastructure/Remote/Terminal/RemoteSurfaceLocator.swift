// Supacode-specific glue for the Muxy-protocol remote server (not ported from Muxy).

import Foundation
import SupacodeSettingsShared

/// Resolves a remote pane UUID to the live `GhosttySurfaceView` (and its
/// worktree) that hosts it, via `WorktreeTerminalManager.surfaceView(id:)`.
@MainActor
enum RemoteSurfaceLocator {
  private static let logger = SupaLogger("RemoteSurfaceLocator")

  /// The live terminal manager. `WorktreeTerminalManager` has no singleton
  /// (it is created in `supacodeApp.init` and held in `@State`), so the
  /// remote-server bootstrap must assign this once at startup.
  static weak var manager: WorktreeTerminalManager?

  /// The surface view hosting `paneID`, or nil when the pane does not exist
  /// (closed, pruned, or the manager reference was never set).
  static func surfaceView(for paneID: UUID) -> GhosttySurfaceView? {
    guard let manager else {
      logger.warning("No WorktreeTerminalManager assigned; remote pane lookup is inert")
      return nil
    }
    return manager.surfaceView(id: paneID)?.view
  }

  /// The worktree whose terminal state contains `paneID`, or nil when no
  /// tracked worktree hosts that pane.
  static func worktreeID(for paneID: UUID) -> Worktree.ID? {
    manager?.surfaceView(id: paneID)?.worktreeID
  }
}
