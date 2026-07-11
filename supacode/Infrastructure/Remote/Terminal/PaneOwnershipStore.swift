// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.

import Foundation
import Observation
import SystemConfiguration

/// Tracks which client (the Mac itself, or a paired remote device) currently
/// owns each terminal pane. A pane owned by a remote client streams its PTY
/// output to that client instead of rendering input from the Mac.
@MainActor
@Observable
final class PaneOwnershipStore {
  static let shared = PaneOwnershipStore()

  var macDeviceName: String = "Mac"

  private var owners: [UUID: PaneOwnerDTO] = [:]
  private var deviceNames: [UUID: String] = [:]
  private var ownedPanesByClient: [UUID: Set<UUID>] = [:]

  var onOwnershipChanged: ((UUID, PaneOwnerDTO) -> Void)?

  private init() {
    // Reads `.shared` (rather than capturing `self`) on purpose: capturing this
    // non-Sendable @MainActor instance across the detached task is a Swift 6
    // concurrency error. Safe because the detached body runs after `shared` is
    // assigned.
    Task.detached(priority: .utility) {
      guard let name = SCDynamicStoreCopyComputerName(nil, nil) as String?,
        !name.isEmpty
      else { return }
      await MainActor.run { PaneOwnershipStore.shared.macDeviceName = name }
    }
  }

  func owner(for paneID: UUID) -> PaneOwnerDTO {
    owners[paneID] ?? .mac(deviceName: macDeviceName)
  }

  func isOwnedByMac(_ paneID: UUID) -> Bool {
    if case .mac = owner(for: paneID) { return true }
    return false
  }

  func isOwnedBy(clientID: UUID, paneID: UUID) -> Bool {
    if case .remote(let id, _) = owner(for: paneID), id == clientID { return true }
    return false
  }

  func remoteOwner(for paneID: UUID) -> UUID? {
    if case .remote(let clientID, _) = owners[paneID] { return clientID }
    return nil
  }

  func panes(ownedBy clientID: UUID) -> [UUID] {
    Array(ownedPanesByClient[clientID] ?? [])
  }

  func registerDevice(clientID: UUID, name: String) {
    deviceNames[clientID] = name
  }

  func deviceName(for clientID: UUID) -> String? {
    deviceNames[clientID]
  }

  func assign(paneID: UUID, to clientID: UUID) {
    let name = deviceNames[clientID] ?? "Mobile"
    if case .remote(let existing, _) = owners[paneID], existing != clientID {
      ownedPanesByClient[existing]?.remove(paneID)
    }
    let newOwner = PaneOwnerDTO.remote(deviceID: clientID, deviceName: name)
    owners[paneID] = newOwner
    ownedPanesByClient[clientID, default: []].insert(paneID)
    onOwnershipChanged?(paneID, newOwner)
  }

  func releaseToMac(paneID: UUID) {
    if case .remote(let clientID, _) = owners[paneID] {
      ownedPanesByClient[clientID]?.remove(paneID)
    }
    owners[paneID] = nil
    let owner = PaneOwnerDTO.mac(deviceName: macDeviceName)
    onOwnershipChanged?(paneID, owner)
  }

  func releaseAll(clientID: UUID) {
    guard let panes = ownedPanesByClient.removeValue(forKey: clientID) else { return }
    for paneID in panes {
      owners[paneID] = nil
      let owner = PaneOwnerDTO.mac(deviceName: macDeviceName)
      onOwnershipChanged?(paneID, owner)
    }
    deviceNames.removeValue(forKey: clientID)
  }
}
