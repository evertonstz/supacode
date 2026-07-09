// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
// Adapted for Supacode: pane resolution goes through RemoteSurfaceLocator and
// ownership checks are the caller's (server delegate's) responsibility.

import Foundation
import GhosttyKit
import SupacodeSettingsShared

/// Pane-level terminal operations for the remote server delegate: read the
/// cell grid, inject raw input, resize the PTY, and scroll. No ownership
/// gating here; the delegate validates the requesting client first.
@MainActor
enum RemoteTerminalControl {
  private static let logger = SupaLogger("RemoteTerminalControl")

  /// Reads the pane's visible cell grid plus cursor and mode state, or nil
  /// when the pane has no live surface or the read fails.
  static func readCells(paneID: UUID) -> TerminalCellsDTO? {
    guard let surface = liveSurface(for: paneID) else { return nil }

    var out = ghostty_cells_s()
    guard ghostty_surface_read_cells(surface, &out) else { return nil }
    defer { ghostty_surface_free_cells(surface, &out) }

    let total = Int(out.cells_len)
    var cells: [TerminalCellDTO] = []
    cells.reserveCapacity(total)
    if let ptr = out.cells {
      for index in 0..<total {
        let cell = ptr[index]
        cells.append(
          TerminalCellDTO(
            codepoint: cell.codepoint,
            fg: cell.fg_rgb,
            bg: cell.bg_rgb,
            flags: cell.flags
          )
        )
      }
    }

    return TerminalCellsDTO(
      paneID: paneID,
      cols: out.cols,
      rows: out.rows,
      cursorX: out.cursor_x,
      cursorY: out.cursor_y,
      cursorVisible: out.cursor_visible,
      defaultFg: out.default_fg,
      defaultBg: out.default_bg,
      cells: cells,
      altScreen: out.alt_screen,
      cursorKeys: out.cursor_keys,
      bracketedPaste: out.bracketed_paste,
      focusEvent: out.focus_event,
      mouseEvent: out.mouse_event,
      mouseFormat: out.mouse_format
    )
  }

  /// Writes raw bytes straight to the pane's PTY, bypassing Ghostty's key
  /// encoding (the remote client already encoded its input).
  static func sendRawInput(paneID: UUID, bytes: Data) {
    guard !bytes.isEmpty, let surface = liveSurface(for: paneID) else { return }
    bytes.withUnsafeBytes { raw in
      guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
      ghostty_surface_send_input_raw(surface, base, UInt(bytes.count))
    }
  }

  /// Resizes the pane's PTY to the remote client's grid by converting the
  /// requested cols/rows into pixels via the surface's current cell metrics.
  static func resize(paneID: UUID, cols: UInt32, rows: UInt32) {
    guard let surface = liveSurface(for: paneID) else { return }
    let size = ghostty_surface_size(surface)
    guard size.cell_width_px > 0, size.cell_height_px > 0 else {
      logger.warning("Cannot resize pane \(paneID): cell metrics not yet available")
      return
    }
    let width = cols * size.cell_width_px
    let height = rows * size.cell_height_px
    ghostty_surface_set_size(surface, width, height)
  }

  /// Forwards a scroll gesture to the pane. `precise` marks trackpad-style
  /// pixel deltas (mods bit 0), matching Ghostty's scroll-mods encoding.
  static func scroll(paneID: UUID, deltaX: Double, deltaY: Double, precise: Bool) {
    guard let surface = liveSurface(for: paneID) else { return }
    let mods: ghostty_input_scroll_mods_t = precise ? 1 : 0
    ghostty_surface_mouse_scroll(surface, deltaX, deltaY, mods)
  }

  private static func liveSurface(for paneID: UUID) -> ghostty_surface_t? {
    guard let view = RemoteSurfaceLocator.surfaceView(for: paneID) else {
      logger.warning("No terminal surface for pane \(paneID)")
      return nil
    }
    guard let surface = view.surface else {
      logger.warning("Surface view for pane \(paneID) has no live ghostty surface")
      return nil
    }
    return surface
  }
}
