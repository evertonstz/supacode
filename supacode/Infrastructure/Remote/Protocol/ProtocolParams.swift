// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
// swiftlint:disable identifier_name
// Verbatim port: `fg`/`bg` are wire property names in the Muxy protocol.

import Foundation

public nonisolated struct SelectProjectParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct ExtensionRequestParams: Codable, Sendable {
  public let `extension`: String
  public let action: String
  public let payload: MuxyJSON

  public init(extension: String, action: String, payload: MuxyJSON = .null) {
    self.extension = `extension`
    self.action = action
    self.payload = payload
  }
}

public nonisolated struct ExtensionResultDTO: Codable, Sendable {
  public let payload: MuxyJSON

  public init(payload: MuxyJSON) {
    self.payload = payload
  }
}

public nonisolated struct ListProjectsByWorkspaceParams: Codable, Sendable {
  public let workspaceID: UUID
  public init(workspaceID: UUID) {
    self.workspaceID = workspaceID
  }
}

public nonisolated struct ListWorktreesParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct SelectWorktreeParams: Codable, Sendable {
  public let projectID: UUID
  public let worktreeID: UUID
  public init(projectID: UUID, worktreeID: UUID) {
    self.projectID = projectID
    self.worktreeID = worktreeID
  }
}

public nonisolated struct GetWorkspaceParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct CreateTabParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID?
  public let kind: TabKindDTO
  public init(projectID: UUID, areaID: UUID? = nil, kind: TabKindDTO = .terminal) {
    self.projectID = projectID
    self.areaID = areaID
    self.kind = kind
  }
}

public nonisolated struct CloseTabParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID
  public let tabID: UUID
  public init(projectID: UUID, areaID: UUID, tabID: UUID) {
    self.projectID = projectID
    self.areaID = areaID
    self.tabID = tabID
  }
}

public nonisolated struct SelectTabParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID
  public let tabID: UUID
  public init(projectID: UUID, areaID: UUID, tabID: UUID) {
    self.projectID = projectID
    self.areaID = areaID
    self.tabID = tabID
  }
}

public nonisolated struct SplitAreaParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID
  public let direction: SplitDirectionDTO
  public let position: SplitPositionDTO
  public init(projectID: UUID, areaID: UUID, direction: SplitDirectionDTO, position: SplitPositionDTO) {
    self.projectID = projectID
    self.areaID = areaID
    self.direction = direction
    self.position = position
  }
}

public nonisolated enum SplitPositionDTO: String, Codable, Sendable {
  case first
  case second
}

public nonisolated struct CloseAreaParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID
  public init(projectID: UUID, areaID: UUID) {
    self.projectID = projectID
    self.areaID = areaID
  }
}

public nonisolated struct FocusAreaParams: Codable, Sendable {
  public let projectID: UUID
  public let areaID: UUID
  public init(projectID: UUID, areaID: UUID) {
    self.projectID = projectID
    self.areaID = areaID
  }
}

public nonisolated struct TerminalInputParams: Codable, Sendable {
  public let paneID: UUID
  public let bytes: Data
  public init(paneID: UUID, bytes: Data) {
    self.paneID = paneID
    self.bytes = bytes
  }
}

public nonisolated struct TerminalResizeParams: Codable, Sendable {
  public let paneID: UUID
  public let cols: UInt32
  public let rows: UInt32
  public init(paneID: UUID, cols: UInt32, rows: UInt32) {
    self.paneID = paneID
    self.cols = cols
    self.rows = rows
  }
}

public nonisolated struct RegisterDeviceParams: Codable, Sendable {
  public let deviceName: String
  public init(deviceName: String) {
    self.deviceName = deviceName
  }
}

public nonisolated struct PairDeviceParams: Codable, Sendable {
  public let deviceID: UUID
  public let deviceName: String
  public let token: String
  public let theme: ClientThemeDTO?
  public init(deviceID: UUID, deviceName: String, token: String, theme: ClientThemeDTO? = nil) {
    self.deviceID = deviceID
    self.deviceName = deviceName
    self.token = token
    self.theme = theme
  }
}

public nonisolated struct AuthenticateDeviceParams: Codable, Sendable {
  public let deviceID: UUID
  public let deviceName: String
  public let token: String
  public let theme: ClientThemeDTO?
  public init(deviceID: UUID, deviceName: String, token: String, theme: ClientThemeDTO? = nil) {
    self.deviceID = deviceID
    self.deviceName = deviceName
    self.token = token
    self.theme = theme
  }
}

public nonisolated struct PairingResultDTO: Codable, Sendable {
  public let clientID: UUID
  public let deviceName: String
  public let themeFg: UInt32?
  public let themeBg: UInt32?
  public let themePalette: [UInt32]?
  public init(
    clientID: UUID, deviceName: String, themeFg: UInt32? = nil, themeBg: UInt32? = nil, themePalette: [UInt32]? = nil
  ) {
    self.clientID = clientID
    self.deviceName = deviceName
    self.themeFg = themeFg
    self.themeBg = themeBg
    self.themePalette = themePalette
  }
}

public nonisolated struct DeviceInfoDTO: Codable, Sendable {
  public let clientID: UUID
  public let deviceName: String
  public let themeFg: UInt32?
  public let themeBg: UInt32?
  public let themePalette: [UInt32]?
  public init(
    clientID: UUID, deviceName: String, themeFg: UInt32? = nil, themeBg: UInt32? = nil, themePalette: [UInt32]? = nil
  ) {
    self.clientID = clientID
    self.deviceName = deviceName
    self.themeFg = themeFg
    self.themeBg = themeBg
    self.themePalette = themePalette
  }
}

public nonisolated enum PaneOwnerDTO: Codable, Sendable, Equatable {
  case mac(deviceName: String)
  case remote(deviceID: UUID, deviceName: String)

  public var displayName: String {
    switch self {
    case .mac(let name): name
    case .remote(_, let name): name
    }
  }
}

public nonisolated struct TakeOverPaneParams: Codable, Sendable {
  public let paneID: UUID
  public let cols: UInt32
  public let rows: UInt32
  public init(paneID: UUID, cols: UInt32, rows: UInt32) {
    self.paneID = paneID
    self.cols = cols
    self.rows = rows
  }
}

public nonisolated struct ReleasePaneParams: Codable, Sendable {
  public let paneID: UUID
  public init(paneID: UUID) {
    self.paneID = paneID
  }
}

public nonisolated struct PaneOwnershipEventDTO: Codable, Sendable {
  public let paneID: UUID
  public let owner: PaneOwnerDTO
  public init(paneID: UUID, owner: PaneOwnerDTO) {
    self.paneID = paneID
    self.owner = owner
  }
}

public nonisolated struct DeviceThemeEventDTO: Codable, Sendable {
  public let fg: UInt32
  public let bg: UInt32
  public let palette: [UInt32]?
  public init(fg: UInt32, bg: UInt32, palette: [UInt32]? = nil) {
    self.fg = fg
    self.bg = bg
    self.palette = palette
  }
}

public nonisolated struct ClientThemeDTO: Codable, Sendable, Equatable {
  public static let paletteLimit = 16

  public let fg: UInt32
  public let bg: UInt32
  public let palette: [UInt32]
  public let cursorColor: UInt32?
  public let cursorText: UInt32?
  public let selectionBackground: UInt32?
  public let selectionForeground: UInt32?
  public init(
    fg: UInt32,
    bg: UInt32,
    palette: [UInt32],
    cursorColor: UInt32? = nil,
    cursorText: UInt32? = nil,
    selectionBackground: UInt32? = nil,
    selectionForeground: UInt32? = nil
  ) {
    self.fg = fg
    self.bg = bg
    self.palette = palette
    self.cursorColor = cursorColor
    self.cursorText = cursorText
    self.selectionBackground = selectionBackground
    self.selectionForeground = selectionForeground
  }

  public func capped() -> ClientThemeDTO {
    guard palette.count > Self.paletteLimit else { return self }
    return ClientThemeDTO(
      fg: fg,
      bg: bg,
      palette: Array(palette.prefix(Self.paletteLimit)),
      cursorColor: cursorColor,
      cursorText: cursorText,
      selectionBackground: selectionBackground,
      selectionForeground: selectionForeground
    )
  }
}

public nonisolated struct SetClientThemeParams: Codable, Sendable {
  public let theme: ClientThemeDTO?
  public init(theme: ClientThemeDTO?) {
    self.theme = theme
  }
}

public nonisolated struct TerminalScrollParams: Codable, Sendable {
  public let paneID: UUID
  public let deltaX: Double
  public let deltaY: Double
  public let precise: Bool
  public init(paneID: UUID, deltaX: Double, deltaY: Double, precise: Bool) {
    self.paneID = paneID
    self.deltaX = deltaX
    self.deltaY = deltaY
    self.precise = precise
  }
}

public nonisolated struct GetTerminalContentParams: Codable, Sendable {
  public let paneID: UUID
  public init(paneID: UUID) {
    self.paneID = paneID
  }
}

public nonisolated struct TerminalContentDTO: Codable, Sendable {
  public let paneID: UUID
  public let content: String
  public let cols: UInt32
  public let rows: UInt32

  public init(paneID: UUID, content: String, cols: UInt32, rows: UInt32) {
    self.paneID = paneID
    self.content = content
    self.cols = cols
    self.rows = rows
  }
}

public nonisolated struct TerminalCellDTO: Codable, Sendable {
  public let codepoint: UInt32
  public let fg: UInt32
  public let bg: UInt32
  public let flags: UInt16

  public init(codepoint: UInt32, fg: UInt32, bg: UInt32, flags: UInt16) {
    self.codepoint = codepoint
    self.fg = fg
    self.bg = bg
    self.flags = flags
  }
}

public nonisolated struct TerminalCellsDTO: Codable, Sendable {
  public let paneID: UUID
  public let cols: UInt32
  public let rows: UInt32
  public let cursorX: UInt32
  public let cursorY: UInt32
  public let cursorVisible: Bool
  public let defaultFg: UInt32
  public let defaultBg: UInt32
  public let cells: [TerminalCellDTO]
  public let altScreen: Bool
  public let cursorKeys: Bool
  public let bracketedPaste: Bool
  public let focusEvent: Bool
  public let mouseEvent: UInt16
  public let mouseFormat: UInt16

  public init(
    paneID: UUID,
    cols: UInt32,
    rows: UInt32,
    cursorX: UInt32,
    cursorY: UInt32,
    cursorVisible: Bool,
    defaultFg: UInt32,
    defaultBg: UInt32,
    cells: [TerminalCellDTO],
    altScreen: Bool = false,
    cursorKeys: Bool = false,
    bracketedPaste: Bool = false,
    focusEvent: Bool = false,
    mouseEvent: UInt16 = 0,
    mouseFormat: UInt16 = 0
  ) {
    self.paneID = paneID
    self.cols = cols
    self.rows = rows
    self.cursorX = cursorX
    self.cursorY = cursorY
    self.cursorVisible = cursorVisible
    self.defaultFg = defaultFg
    self.defaultBg = defaultBg
    self.cells = cells
    self.altScreen = altScreen
    self.cursorKeys = cursorKeys
    self.bracketedPaste = bracketedPaste
    self.focusEvent = focusEvent
    self.mouseEvent = mouseEvent
    self.mouseFormat = mouseFormat
  }
}

public nonisolated enum TerminalCellFlag {
  public static let bold: UInt16 = 1 << 0
  public static let italic: UInt16 = 1 << 1
  public static let faint: UInt16 = 1 << 2
  public static let blink: UInt16 = 1 << 3
  public static let inverse: UInt16 = 1 << 4
  public static let invisible: UInt16 = 1 << 5
  public static let strike: UInt16 = 1 << 6
  public static let underline: UInt16 = 1 << 7
  public static let overline: UInt16 = 1 << 8
  public static let wide: UInt16 = 1 << 9
  public static let spacer: UInt16 = 1 << 10
}

public nonisolated struct TerminalOutputEventDTO: Codable, Sendable {
  public let paneID: UUID
  public let bytes: Data
  public init(paneID: UUID, bytes: Data) {
    self.paneID = paneID
    self.bytes = bytes
  }
}

public nonisolated struct GetVCSStatusParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct VCSRefreshParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct VCSCommitParams: Codable, Sendable {
  public let projectID: UUID
  public let message: String
  public let stageAll: Bool
  public init(projectID: UUID, message: String, stageAll: Bool = false) {
    self.projectID = projectID
    self.message = message
    self.stageAll = stageAll
  }
}

public nonisolated struct VCSPushParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct VCSPullParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct VCSStageFilesParams: Codable, Sendable {
  public let projectID: UUID
  public let paths: [String]
  public init(projectID: UUID, paths: [String]) {
    self.projectID = projectID
    self.paths = paths
  }
}

public nonisolated struct VCSUnstageFilesParams: Codable, Sendable {
  public let projectID: UUID
  public let paths: [String]
  public init(projectID: UUID, paths: [String]) {
    self.projectID = projectID
    self.paths = paths
  }
}

public nonisolated struct VCSDiscardFilesParams: Codable, Sendable {
  public let projectID: UUID
  public let paths: [String]
  public let untrackedPaths: [String]
  public init(projectID: UUID, paths: [String], untrackedPaths: [String]) {
    self.projectID = projectID
    self.paths = paths
    self.untrackedPaths = untrackedPaths
  }
}

public nonisolated struct VCSListBranchesParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct VCSSwitchBranchParams: Codable, Sendable {
  public let projectID: UUID
  public let branch: String
  public init(projectID: UUID, branch: String) {
    self.projectID = projectID
    self.branch = branch
  }
}

public nonisolated struct VCSCreateBranchParams: Codable, Sendable {
  public let projectID: UUID
  public let name: String
  public init(projectID: UUID, name: String) {
    self.projectID = projectID
    self.name = name
  }
}

public nonisolated struct VCSCreatePRParams: Codable, Sendable {
  public let projectID: UUID
  public let title: String
  public let body: String
  public let baseBranch: String?
  public let draft: Bool
  public init(projectID: UUID, title: String, body: String, baseBranch: String?, draft: Bool) {
    self.projectID = projectID
    self.title = title
    self.body = body
    self.baseBranch = baseBranch
    self.draft = draft
  }
}

public nonisolated enum VCSMergeMethodDTO: String, Codable, Sendable {
  case merge
  case squash
  case rebase
}

public nonisolated struct VCSMergePullRequestParams: Codable, Sendable {
  public let projectID: UUID
  public let number: Int
  public let method: VCSMergeMethodDTO
  public let deleteBranch: Bool
  public init(projectID: UUID, number: Int, method: VCSMergeMethodDTO, deleteBranch: Bool) {
    self.projectID = projectID
    self.number = number
    self.method = method
    self.deleteBranch = deleteBranch
  }
}

public nonisolated struct VCSAddWorktreeParams: Codable, Sendable {
  public let projectID: UUID
  public let name: String
  public let branch: String
  public let createBranch: Bool
  public let baseBranch: String?
  public init(
    projectID: UUID,
    name: String,
    branch: String,
    createBranch: Bool,
    baseBranch: String? = nil
  ) {
    self.projectID = projectID
    self.name = name
    self.branch = branch
    self.createBranch = createBranch
    self.baseBranch = baseBranch
  }
}

public nonisolated struct VCSRemoveWorktreeParams: Codable, Sendable {
  public let projectID: UUID
  public let worktreeID: UUID
  public init(projectID: UUID, worktreeID: UUID) {
    self.projectID = projectID
    self.worktreeID = worktreeID
  }
}

public nonisolated struct VCSGetDiffParams: Codable, Sendable {
  public let projectID: UUID
  public let filePath: String
  public let forceFull: Bool

  public init(projectID: UUID, filePath: String, forceFull: Bool = false) {
    self.projectID = projectID
    self.filePath = filePath
    self.forceFull = forceFull
  }
}

public nonisolated struct GetProjectLogoParams: Codable, Sendable {
  public let projectID: UUID
  public init(projectID: UUID) {
    self.projectID = projectID
  }
}

public nonisolated struct ProjectLogoDTO: Codable, Sendable {
  public let projectID: UUID
  public let pngData: String

  public init(projectID: UUID, pngData: String) {
    self.projectID = projectID
    self.pngData = pngData
  }
}

public nonisolated struct MarkNotificationReadParams: Codable, Sendable {
  public let notificationID: UUID
  public init(notificationID: UUID) {
    self.notificationID = notificationID
  }
}

public nonisolated struct SubscribeParams: Codable, Sendable {
  public let events: [MuxyEventKind]
  public init(events: [MuxyEventKind]) {
    self.events = events
  }
}

public nonisolated struct UnsubscribeParams: Codable, Sendable {
  public let events: [MuxyEventKind]
  public init(events: [MuxyEventKind]) {
    self.events = events
  }
}
// swiftlint:enable identifier_name
