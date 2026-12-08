// magic-switch — GPL-3.0-or-later. See LICENSE.

import Foundation

/// A Bluetooth address normalised to IOBluetooth's `aa-bb-cc-dd-ee-ff` form.
/// Accepts `:` or `-` separators and either case.
public struct BluetoothAddress: Hashable, Codable, CustomStringConvertible, Sendable {
  public let value: String

  public init?(_ raw: String) {
    let hex = raw.lowercased().filter { $0.isHexDigit }
    let separators = raw.filter { $0 == ":" || $0 == "-" }
    let stripped = raw.filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
    guard hex.count == 12, stripped.count == 12,
      separators.isEmpty || separators.count == 5
    else { return nil }
    var parts: [String] = []
    var i = hex.startIndex
    for _ in 0..<6 {
      let j = hex.index(i, offsetBy: 2)
      parts.append(String(hex[i..<j]))
      i = j
    }
    value = parts.joined(separator: "-")
  }

  public var description: String { value }

  public init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    guard let parsed = BluetoothAddress(raw) else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "Not a Bluetooth address: \(raw)"))
    }
    self = parsed
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    try c.encode(value)
  }
}

/// The only kinds magic-switch manages. The kind changes labels and defaults;
/// the switching code is identical.
public enum DeviceKind: String, Codable, CaseIterable, Sendable {
  case keyboard
  case trackpad

  /// Switch order when moving several devices: keyboard first.
  public var order: Int {
    switch self {
    case .keyboard: return 0
    case .trackpad: return 1
    }
  }
}

public struct ManagedDevice: Codable, Equatable, Sendable {
  public var kind: DeviceKind
  public var name: String
  public var address: BluetoothAddress

  public init(kind: DeviceKind, name: String, address: BluetoothAddress) {
    self.kind = kind
    self.name = name
    self.address = address
  }
}

/// Which managed devices a command acts on.
public enum DeviceSelection: Equatable, Sendable {
  case all
  case only(DeviceKind)

  public init?(_ raw: String) {
    if raw == "all" {
      self = .all
    } else if let kind = DeviceKind(rawValue: raw) {
      self = .only(kind)
    } else {
      return nil
    }
  }
}
