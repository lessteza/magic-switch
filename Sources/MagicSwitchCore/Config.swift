// magic-switch — GPL-3.0-or-later. See LICENSE.

import Foundation

public enum ConfigError: Error, CustomStringConvertible, Equatable {
  case notFound(String)
  case unreadable(String)
  case duplicateKind(DeviceKind)
  case duplicateAddress(BluetoothAddress)

  public var description: String {
    switch self {
    case .notFound(let path): return "no config at \(path). run: msw init --name <MBP|MBA|MS>"
    case .unreadable(let why): return "config unreadable: \(why)"
    case .duplicateKind(let k): return "config lists more than one \(k.rawValue)"
    case .duplicateAddress(let a): return "config lists \(a) twice"
    }
  }
}

/// `~/Library/Application Support/magic-switch/config.json`.
/// One keyboard and one trackpad at most: that is the whole allow-list.
public struct Config: Codable, Equatable, Sendable {
  public var hostName: String
  public var devices: [ManagedDevice]

  public init(hostName: String, devices: [ManagedDevice] = []) {
    self.hostName = hostName
    self.devices = devices
  }

  public static var defaultDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/magic-switch", isDirectory: true)
  }

  public static var defaultURL: URL {
    if let override = ProcessInfo.processInfo.environment["MAGIC_SWITCH_CONFIG"] {
      return URL(fileURLWithPath: override)
    }
    return defaultDirectory.appendingPathComponent("config.json")
  }

  public func validate() throws {
    var kinds = Set<DeviceKind>()
    var addresses = Set<BluetoothAddress>()
    for d in devices {
      guard kinds.insert(d.kind).inserted else { throw ConfigError.duplicateKind(d.kind) }
      guard addresses.insert(d.address).inserted else {
        throw ConfigError.duplicateAddress(d.address)
      }
    }
  }

  public static func decode(_ data: Data) throws -> Config {
    let config: Config
    do {
      config = try JSONDecoder().decode(Config.self, from: data)
    } catch {
      throw ConfigError.unreadable(String(describing: error))
    }
    try config.validate()
    return config
  }

  public func encoded() throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try e.encode(self)
  }

  public static func load(from url: URL = defaultURL) throws -> Config {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw ConfigError.notFound(url.path)
    }
    return try decode(try Data(contentsOf: url))
  }

  public func save(to url: URL = defaultURL) throws {
    try validate()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoded().write(to: url, options: .atomic)
  }

  /// Adds or replaces the device of this kind.
  public mutating func set(_ device: ManagedDevice) throws {
    var next = devices.filter { $0.kind != device.kind }
    next.append(device)
    next.sort { $0.kind.order < $1.kind.order }
    let candidate = Config(hostName: hostName, devices: next)
    try candidate.validate()
    devices = next
  }

  public mutating func remove(_ kind: DeviceKind) {
    devices.removeAll { $0.kind == kind }
  }

  public func devices(for selection: DeviceSelection) -> [ManagedDevice] {
    let picked: [ManagedDevice]
    switch selection {
    case .all: picked = devices
    case .only(let kind): picked = devices.filter { $0.kind == kind }
    }
    return picked.sorted { $0.kind.order < $1.kind.order }
  }

  public var allowList: AllowList { AllowList(devices.map(\.address)) }
}

/// The safety boundary: nothing outside this set is ever connected, paired,
/// unpaired or disconnected. The Logitech mouse is never in it.
public struct AllowList: Sendable {
  public let addresses: Set<BluetoothAddress>

  public init(_ addresses: [BluetoothAddress]) {
    self.addresses = Set(addresses)
  }

  public func permits(_ address: BluetoothAddress) -> Bool {
    addresses.contains(address)
  }

  /// Same check for a raw IOBluetooth `addressString`; unparseable is refused.
  public func permits(raw: String?) -> Bool {
    guard let raw, let address = BluetoothAddress(raw) else { return false }
    return permits(address)
  }
}
