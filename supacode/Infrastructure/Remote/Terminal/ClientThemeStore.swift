// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.

import Foundation

/// Stores the terminal theme each remote client reported at pairing time,
/// keyed by client ID. Storage only: applying a client theme to a live
/// surface is a consumer concern and intentionally not ported here.
@MainActor
final class ClientThemeStore {
  static let shared = ClientThemeStore()

  private var themes: [UUID: ClientThemeDTO] = [:]

  private init() {}

  func setTheme(_ theme: ClientThemeDTO?, for clientID: UUID) {
    themes[clientID] = theme?.capped()
  }

  func theme(for clientID: UUID) -> ClientThemeDTO? {
    themes[clientID]
  }

  func clear(for clientID: UUID) {
    themes.removeValue(forKey: clientID)
  }
}
