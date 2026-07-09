// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.

import Foundation

public nonisolated enum MuxyJSON: Codable, Sendable, Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([MuxyJSON])
  case object([String: MuxyJSON])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
      return
    }
    if let bool = try? container.decode(Bool.self) {
      self = .bool(bool)
      return
    }
    if let number = try? container.decode(Double.self) {
      self = .number(number)
      return
    }
    if let string = try? container.decode(String.self) {
      self = .string(string)
      return
    }
    if let array = try? container.decode([MuxyJSON].self) {
      self = .array(array)
      return
    }
    if let object = try? container.decode([String: MuxyJSON].self) {
      self = .object(object)
      return
    }
    throw DecodingError.dataCorruptedError(
      in: container,
      debugDescription: "Unsupported JSON value"
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  public func encoded() throws -> Data {
    try JSONEncoder().encode(self)
  }

  public static func decoded(from data: Data) throws -> MuxyJSON {
    try JSONDecoder().decode(MuxyJSON.self, from: data)
  }
}
