import Foundation
import Testing

@testable import supacode

struct RemoteWireIDTests {
  @Test func sameInputAlwaysDerivesSameUUID() {
    let raw = "/Users/example/repos/supacode"
    #expect(RemoteWireID.uuid(for: raw) == RemoteWireID.uuid(for: raw))
  }

  @Test func distinctInputsDeriveDistinctUUIDs() {
    #expect(RemoteWireID.uuid(for: "/a") != RemoteWireID.uuid(for: "/b"))
  }

  @Test func derivedUUIDCarriesVersionAndVariantBits() {
    let uuid = RemoteWireID.uuid(for: "user@host:22/home/user/repo").uuid
    #expect(uuid.6 & 0xF0 == 0x50)
    #expect(uuid.8 & 0xC0 == 0x80)
  }
}
