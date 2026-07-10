// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
//
// Applies a remote client's reported terminal theme to a live Ghostty surface
// (and reverts it back to the Mac's base config). Muxy reaches the base config
// via `GhosttyService.shared.config`; Supacode has no shared config singleton,
// so the owning `GhosttyRuntime` is passed in (resolved from the pane's
// `GhosttySurfaceView` at the call site).

import Foundation
import GhosttyKit
import SupacodeSettingsShared

@MainActor
enum ClientThemeApplier {
  private static let logger = SupaLogger("ClientThemeApplier")

  /// Overlays `theme` onto a clone of `runtime`'s base config and pushes it to
  /// `surface`, recoloring only that surface.
  static func apply(
    _ theme: ClientThemeDTO,
    to surface: ghostty_surface_t,
    runtime: GhosttyRuntime
  ) {
    guard let config = runtime.cloneConfig() else { return }
    defer { ghostty_config_free(config) }

    guard loadColors(theme, into: config) else { return }
    ghostty_config_finalize(config)
    ghostty_surface_update_config(surface, config)
  }

  /// Reverts `surface` back to `runtime`'s base (un-cloned) config, restoring
  /// the Mac's colors.
  static func revert(_ surface: ghostty_surface_t, runtime: GhosttyRuntime) {
    guard let base = runtime.baseConfig() else { return }
    ghostty_surface_update_config(surface, base)
  }

  private static func loadColors(_ theme: ClientThemeDTO, into config: ghostty_config_t) -> Bool {
    let contents = configText(for: theme)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("supacode-client-theme-\(UUID().uuidString).conf")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
      try Data(contents.utf8).write(to: url, options: .atomic)
    } catch {
      logger.error("Failed to write client theme config: \(error.localizedDescription)")
      return false
    }
    url.path.withCString { ghostty_config_load_file(config, $0) }
    return true
  }

  static func configText(for theme: ClientThemeDTO) -> String {
    var lines: [String] = []
    for (index, color) in theme.palette.prefix(ClientThemeDTO.paletteLimit).enumerated() {
      lines.append("palette = \(index)=\(hex(color))")
    }
    lines.append("background = \(hex(theme.bg))")
    lines.append("foreground = \(hex(theme.fg))")
    appendColor(theme.cursorColor, key: "cursor-color", to: &lines)
    appendColor(theme.cursorText, key: "cursor-text", to: &lines)
    appendColor(theme.selectionBackground, key: "selection-background", to: &lines)
    appendColor(theme.selectionForeground, key: "selection-foreground", to: &lines)
    return lines.joined(separator: "\n") + "\n"
  }

  private static func appendColor(_ value: UInt32?, key: String, to lines: inout [String]) {
    guard let value else { return }
    lines.append("\(key) = \(hex(value))")
  }

  private static func hex(_ value: UInt32) -> String {
    let red = (value >> 16) & 0xFF
    let green = (value >> 8) & 0xFF
    let blue = value & 0xFF
    return String(format: "#%02x%02x%02x", red, green, blue)
  }
}
