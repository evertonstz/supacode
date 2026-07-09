import Foundation
import Testing

@testable import supacode

@MainActor
struct ApprovedDevicesStoreTests {
  private final class InMemoryPersistence: ApprovedDevicesPersisting {
    var stored: [ApprovedDevice] = []
    func loadDevices() throws -> [ApprovedDevice] { stored }
    func saveDevices(_ devices: [ApprovedDevice]) throws { stored = devices }
  }

  @Test func approvedDeviceValidatesWithItsToken() {
    let store = ApprovedDevicesStore(persistence: InMemoryPersistence())
    let deviceID = UUID()
    store.approve(deviceID: deviceID, name: "Pixel 9", token: "secret")

    #expect(store.validate(deviceID: deviceID, token: "secret") != nil)
    #expect(store.validate(deviceID: deviceID, token: "wrong") == nil)
    #expect(store.validate(deviceID: UUID(), token: "secret") == nil)
  }

  @Test func storePersistsOnlyTokenHashes() {
    let persistence = InMemoryPersistence()
    let store = ApprovedDevicesStore(persistence: persistence)
    store.approve(deviceID: UUID(), name: "Pixel 9", token: "secret")

    let saved = persistence.stored.first
    #expect(saved?.tokenHash == ApprovedDevicesStore.hash("secret"))
    #expect(saved?.tokenHash.contains("secret") == false)
  }

  @Test func revokeRemovesDeviceAndNotifies() {
    let store = ApprovedDevicesStore(persistence: InMemoryPersistence())
    let deviceID = UUID()
    var revoked: [UUID] = []
    store.onRevoke = { revoked.append($0) }
    store.approve(deviceID: deviceID, name: "Pixel 9", token: "secret")

    store.revoke(deviceID: deviceID)

    #expect(revoked == [deviceID])
    #expect(store.devices.isEmpty)
    #expect(store.validate(deviceID: deviceID, token: "secret") == nil)
  }

  @Test func reapprovingKnownDeviceRotatesTokenAndKeepsApprovalDate() {
    let store = ApprovedDevicesStore(persistence: InMemoryPersistence())
    let deviceID = UUID()
    store.approve(deviceID: deviceID, name: "Pixel 9", token: "old")
    let approvedAt = store.devices.first?.approvedAt

    store.approve(deviceID: deviceID, name: "Pixel 9 Pro", token: "new")

    #expect(store.devices.count == 1)
    #expect(store.devices.first?.approvedAt == approvedAt)
    #expect(store.devices.first?.name == "Pixel 9 Pro")
    #expect(store.validate(deviceID: deviceID, token: "old") == nil)
    #expect(store.validate(deviceID: deviceID, token: "new") != nil)
  }

  @Test func filePersistenceRoundTrips() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appending(path: "approved-devices-test-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let persistence = FileApprovedDevicesPersistence(fileURL: fileURL)
    let device = ApprovedDevice(
      id: UUID(),
      name: "Pixel 9",
      tokenHash: ApprovedDevicesStore.hash("secret"),
      approvedAt: Date(timeIntervalSince1970: 1_700_000_000),
      lastSeenAt: nil
    )

    try persistence.saveDevices([device])
    let loaded = try persistence.loadDevices()

    #expect(loaded == [device])
  }
}
