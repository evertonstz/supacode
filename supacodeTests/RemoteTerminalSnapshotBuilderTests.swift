import Foundation
import Testing

@testable import supacode

struct RemoteTerminalSnapshotBuilderTests {
  private func makeSnapshot(
    cols: UInt32 = 2,
    rows: UInt32 = 2,
    cells: [TerminalCellDTO]? = nil,
    cursorX: UInt32 = 0,
    cursorY: UInt32 = 0,
    cursorVisible: Bool = true,
    altScreen: Bool = false,
    cursorKeys: Bool = false,
    bracketedPaste: Bool = false,
    focusEvent: Bool = false,
    mouseEvent: UInt16 = 0,
    mouseFormat: UInt16 = 0
  ) -> TerminalCellsDTO {
    let defaultFg: UInt32 = 0xFFFFFF
    let defaultBg: UInt32 = 0x000000
    let blank = TerminalCellDTO(codepoint: 0x20, fg: defaultFg, bg: defaultBg, flags: 0)
    return TerminalCellsDTO(
      paneID: UUID(),
      cols: cols,
      rows: rows,
      cursorX: cursorX,
      cursorY: cursorY,
      cursorVisible: cursorVisible,
      defaultFg: defaultFg,
      defaultBg: defaultBg,
      cells: cells ?? Array(repeating: blank, count: Int(cols * rows)),
      altScreen: altScreen,
      cursorKeys: cursorKeys,
      bracketedPaste: bracketedPaste,
      focusEvent: focusEvent,
      mouseEvent: mouseEvent,
      mouseFormat: mouseFormat
    )
  }

  private func text(_ snapshot: TerminalCellsDTO) -> String {
    String(bytes: RemoteTerminalSnapshotBuilder.buildBytes(from: snapshot), encoding: .utf8) ?? ""
  }

  @Test func repaintStartsWithResetClearAndHome() {
    let output = text(makeSnapshot())
    #expect(output.hasPrefix("\u{1B}[0m\u{1B}[2J\u{1B}[H"))
  }

  @Test func repaintPositionsCursorOneBased() {
    let output = text(makeSnapshot(cursorX: 1, cursorY: 1))
    #expect(output.contains("\u{1B}[2;2H"))
  }

  @Test func altScreenIsEnteredBeforeClearing() {
    let output = text(makeSnapshot(altScreen: true))
    let altRange = output.range(of: "\u{1B}[?1049h")
    let clearRange = output.range(of: "\u{1B}[2J")
    #expect(altRange != nil && clearRange != nil)
    if let altRange, let clearRange {
      #expect(altRange.lowerBound < clearRange.lowerBound)
    }
  }

  @Test func terminalModesAreReplayed() {
    let output = text(
      makeSnapshot(
        cursorVisible: false,
        cursorKeys: true,
        bracketedPaste: true,
        focusEvent: true,
        mouseEvent: 1002,
        mouseFormat: 1006
      ))
    #expect(output.contains("\u{1B}[?25l"))
    #expect(output.contains("\u{1B}[?1h"))
    #expect(output.contains("\u{1B}[?2004h"))
    #expect(output.contains("\u{1B}[?1004h"))
    #expect(output.contains("\u{1B}[?1002h"))
    #expect(output.contains("\u{1B}[?1006h"))
  }

  @Test func coloredCellEmitsTrueColorSGRAndGlyph() {
    var cells = Array(
      repeating: TerminalCellDTO(codepoint: 0x20, fg: 0xFFFFFF, bg: 0x000000, flags: 0),
      count: 4
    )
    cells[0] = TerminalCellDTO(codepoint: UInt32(UnicodeScalar("A").value), fg: 0xFF0000, bg: 0x000000, flags: 0)
    let output = text(makeSnapshot(cells: cells))
    #expect(output.contains("38;2;255;0;0"))
    #expect(output.contains("A"))
  }

  @Test func mismatchedCellCountProducesEmptyData() {
    let snapshot = makeSnapshot(cells: [TerminalCellDTO(codepoint: 0x20, fg: 0, bg: 0, flags: 0)])
    #expect(RemoteTerminalSnapshotBuilder.buildBytes(from: snapshot).isEmpty)
  }
}
