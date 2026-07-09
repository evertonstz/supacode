// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.

import Foundation

/// Turns a terminal cell-grid snapshot into a byte stream that repaints the
/// full screen on a remote client's terminal emulator: SGR-colored cell runs,
/// cursor placement, and the mode flags (alt screen, bracketed paste, mouse
/// reporting, ...) the remote emulator must mirror.
nonisolated enum RemoteTerminalSnapshotBuilder {
  static func buildBytes(from snapshot: TerminalCellsDTO) -> Data {
    let cols = Int(snapshot.cols)
    let rows = Int(snapshot.rows)
    guard cols > 0, rows > 0, snapshot.cells.count >= cols * rows else { return Data() }

    var output = String()
    output.reserveCapacity(cols * rows * 4)
    output.append("\u{1B}[0m")
    if snapshot.altScreen {
      output.append("\u{1B}[?1049h")
    }
    output.append("\u{1B}[2J")
    output.append("\u{1B}[H")

    var currentFg: UInt32 = snapshot.defaultFg
    var currentBg: UInt32 = snapshot.defaultBg
    var currentFlags: UInt16 = 0

    for row in 0..<rows {
      let trimEnd = lastNonDefaultCellIndex(
        cells: snapshot.cells,
        row: row,
        cols: cols,
        defaultFg: snapshot.defaultFg,
        defaultBg: snapshot.defaultBg
      )

      for col in 0..<(trimEnd + 1) {
        let cell = snapshot.cells[row * cols + col]

        if cell.fg != currentFg || cell.bg != currentBg || cell.flags != currentFlags {
          output.append(
            sgrSequence(
              fg: cell.fg,
              bg: cell.bg,
              flags: cell.flags,
              defaultFg: snapshot.defaultFg,
              defaultBg: snapshot.defaultBg
            )
          )
          currentFg = cell.fg
          currentBg = cell.bg
          currentFlags = cell.flags
        }

        output.append(character(for: cell.codepoint))
      }

      if row < rows - 1 {
        output.append("\u{1B}[0m")
        output.append("\r\n")
        currentFg = snapshot.defaultFg
        currentBg = snapshot.defaultBg
        currentFlags = 0
      }
    }

    output.append("\u{1B}[0m")

    let cursorRow = min(max(Int(snapshot.cursorY) + 1, 1), rows)
    let cursorCol = min(max(Int(snapshot.cursorX) + 1, 1), cols)
    output.append("\u{1B}[\(cursorRow);\(cursorCol)H")

    if !snapshot.cursorVisible {
      output.append("\u{1B}[?25l")
    }

    if snapshot.cursorKeys {
      output.append("\u{1B}[?1h")
    }
    if snapshot.bracketedPaste {
      output.append("\u{1B}[?2004h")
    }
    if snapshot.focusEvent {
      output.append("\u{1B}[?1004h")
    }
    if snapshot.mouseEvent != 0 {
      output.append("\u{1B}[?\(snapshot.mouseEvent)h")
    }
    if snapshot.mouseFormat != 0 {
      output.append("\u{1B}[?\(snapshot.mouseFormat)h")
    }

    return Data(output.utf8)
  }

  private static func lastNonDefaultCellIndex(
    cells: [TerminalCellDTO],
    row: Int,
    cols: Int,
    defaultFg: UInt32,
    defaultBg: UInt32
  ) -> Int {
    let base = row * cols
    var last = -1
    for col in 0..<cols {
      let cell = cells[base + col]
      let isBlank =
        (cell.codepoint == 0 || cell.codepoint == 0x20)
        && cell.fg == defaultFg
        && cell.bg == defaultBg
        && cell.flags == 0
      if !isBlank { last = col }
    }
    return last
  }

  private static func character(for codepoint: UInt32) -> String {
    if codepoint == 0 { return " " }
    guard let scalar = Unicode.Scalar(codepoint) else { return " " }
    return String(Character(scalar))
  }

  private static func sgrSequence(
    fg foreground: UInt32,
    bg background: UInt32,
    flags: UInt16,
    defaultFg: UInt32,
    defaultBg: UInt32
  ) -> String {
    var params = ["0"]

    if flags & TerminalCellFlag.bold != 0 { params.append("1") }
    if flags & TerminalCellFlag.faint != 0 { params.append("2") }
    if flags & TerminalCellFlag.italic != 0 { params.append("3") }
    if flags & TerminalCellFlag.underline != 0 { params.append("4") }
    if flags & TerminalCellFlag.blink != 0 { params.append("5") }
    if flags & TerminalCellFlag.inverse != 0 { params.append("7") }
    if flags & TerminalCellFlag.invisible != 0 { params.append("8") }
    if flags & TerminalCellFlag.strike != 0 { params.append("9") }
    if flags & TerminalCellFlag.overline != 0 { params.append("53") }

    if foreground != defaultFg {
      params.append("38;2;\((foreground >> 16) & 0xFF);\((foreground >> 8) & 0xFF);\(foreground & 0xFF)")
    }
    if background != defaultBg {
      params.append("48;2;\((background >> 16) & 0xFF);\((background >> 8) & 0xFF);\(background & 0xFF)")
    }

    return "\u{1B}[\(params.joined(separator: ";"))m"
  }
}
