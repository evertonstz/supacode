// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
import CryptoKit
import Foundation
import SupacodeSettingsShared

nonisolated struct ApprovedDevice: Codable, Identifiable, Equatable, Sendable {
  let id: UUID
  var name: String
  let tokenHash: String
  let approvedAt: Date
  var lastSeenAt: Date?
}

nonisolated protocol ApprovedDevicesPersisting {
  func loadDevices() throws -> [ApprovedDevice]
  func saveDevices(_ devices: [ApprovedDevice]) throws
}

nonisolated final class FileApprovedDevicesPersistence: ApprovedDevicesPersisting {
  private let fileURL: URL

  init(
    fileURL: URL = SupacodePaths.baseDirectory.appending(
      path: "approved-devices.json",
      directoryHint: .notDirectory
    )
  ) {
    self.fileURL = fileURL
  }

  func loadDevices() throws -> [ApprovedDevice] {
    guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
      return []
    }
    let data = try Data(contentsOf: fileURL)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode([ApprovedDevice].self, from: data)
  }

  func saveDevices(_ devices: [ApprovedDevice]) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(devices)
    let directory = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600],
      ofItemAtPath: fileURL.path(percentEncoded: false)
    )
  }
}

@MainActor
@Observable
final class ApprovedDevicesStore {
  static let shared = ApprovedDevicesStore()

  private static let logger = SupaLogger("ApprovedDevicesStore")

  private(set) var devices: [ApprovedDevice] = []
  private let persistence: any ApprovedDevicesPersisting

  var onRevoke: ((UUID) -> Void)?

  init(persistence: any ApprovedDevicesPersisting = FileApprovedDevicesPersistence()) {
    self.persistence = persistence
    do {
      devices = try persistence.loadDevices()
    } catch {
      Self.logger.error("Failed to load approved devices: \(error)")
    }
  }

  func approve(deviceID: UUID, name: String, token: String) {
    let hash = Self.hash(token)
    let now = Date()
    if let index = devices.firstIndex(where: { $0.id == deviceID }) {
      devices[index] = ApprovedDevice(
        id: deviceID,
        name: name,
        tokenHash: hash,
        approvedAt: devices[index].approvedAt,
        lastSeenAt: now
      )
    } else {
      devices.append(
        ApprovedDevice(
          id: deviceID,
          name: name,
          tokenHash: hash,
          approvedAt: now,
          lastSeenAt: now
        ))
    }
    save()
  }

  func validate(deviceID: UUID, token: String) -> ApprovedDevice? {
    guard let device = devices.first(where: { $0.id == deviceID }) else { return nil }
    let provided = Self.hash(token)
    guard Self.constantTimeEquals(device.tokenHash, provided) else { return nil }
    return device
  }

  func touch(deviceID: UUID) {
    guard let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
    devices[index].lastSeenAt = Date()
    save()
  }

  func rename(deviceID: UUID, to newName: String) {
    guard let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
    devices[index].name = newName
    save()
  }

  func revoke(deviceID: UUID) {
    revoke(deviceIDs: [deviceID])
  }

  func revoke(deviceIDs: Set<UUID>) {
    let removed = devices.filter { deviceIDs.contains($0.id) }
    guard !removed.isEmpty else { return }
    devices.removeAll { deviceIDs.contains($0.id) }
    save()
    removed.forEach { onRevoke?($0.id) }
  }

  static func hash(_ token: String) -> String {
    let digest = SHA256.hash(data: Data(token.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8)
    let right = Array(rhs.utf8)
    guard left.count == right.count else { return false }
    var diff: UInt8 = 0
    for index in left.indices {
      diff |= left[index] ^ right[index]
    }
    return diff == 0
  }

  private func save() {
    do {
      try persistence.saveDevices(devices)
    } catch {
      Self.logger.error("Failed to save approved devices: \(error)")
    }
  }
}
