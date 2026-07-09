import CryptoKit
import Foundation

/// The Muxy remote protocol carries UUIDs on the wire, while Supacode identifies
/// repositories and worktrees by path-derived strings. This maps a string ID to a
/// stable UUID (RFC 4122 version 5 style, SHA-256 based) so the same repository or
/// worktree always presents the same UUID across launches. Reverse lookup is done
/// by re-deriving over live candidates rather than persisting a table.
nonisolated enum RemoteWireID {
  static func uuid(for rawID: String) -> UUID {
    let digest = SHA256.hash(data: Data(rawID.utf8))
    var bytes = Array(digest.prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3],
        bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11],
        bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }
}
