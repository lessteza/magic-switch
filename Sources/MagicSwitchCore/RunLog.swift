// magic-switch — GPL-3.0-or-later. See LICENSE.

import Foundation

/// How a device ended up connected (or not) after a command.
public enum SwitchPath: String, Codable, Sendable {
  case alreadyConnected = "already-connected"
  case reconnect  // bonded: openConnection only, pairing kept
  case pair  // not bonded here: IOBluetoothDevicePair
  case refreshBond = "refresh-bond"  // bonded but refused: remove, then pair
  case closeConnection = "close-connection"  // release, pairing kept
  case unpair  // release via private -remove
  case alreadyReleased = "already-released"
  case repair  // close, then reopen
  case none
}

/// One line of `~/Library/Logs/magic-switch/runs.jsonl`: one device, one command.
/// This is the raw data behind docs/TEST_MATRIX.md.
public struct RunRecord: Codable, Equatable, Sendable {
  public var time: Date
  public var host: String
  public var command: String  // take | release | repair
  public var device: DeviceKind
  public var keepPairing: Bool
  public var path: SwitchPath
  public var ok: Bool
  public var seconds: Double
  public var detail: String
  public var note: String?  // free text from --note, e.g. "T3 run 4"

  public init(
    time: Date, host: String, command: String, device: DeviceKind, keepPairing: Bool,
    path: SwitchPath, ok: Bool, seconds: Double, detail: String, note: String? = nil
  ) {
    self.time = time
    self.host = host
    self.command = command
    self.device = device
    self.keepPairing = keepPairing
    self.path = path
    self.ok = ok
    self.seconds = seconds
    self.detail = detail
    self.note = note
  }
}

public enum RunLog {
  public static var defaultURL: URL {
    if let override = ProcessInfo.processInfo.environment["MAGIC_SWITCH_RUNLOG"] {
      return URL(fileURLWithPath: override)
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/magic-switch/runs.jsonl")
  }

  static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.sortedKeys]
    return e
  }()

  static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()

  public static func line(_ record: RunRecord) throws -> Data {
    var data = try encoder.encode(record)
    data.append(0x0A)
    return data
  }

  public static func append(_ record: RunRecord, to url: URL = defaultURL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try line(record)
    if let handle = try? FileHandle(forWritingTo: url) {
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: data)
    } else {
      try data.write(to: url)
    }
  }

  /// Unreadable lines are skipped, not fatal: the log is append-only test data.
  public static func parse(_ data: Data) -> [RunRecord] {
    data.split(separator: 0x0A).compactMap { try? decoder.decode(RunRecord.self, from: Data($0)) }
  }

  public static func read(from url: URL = defaultURL) -> [RunRecord] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    return parse(data)
  }
}

/// Phase-1 exit numbers per (command, device, path-mode): success rate and
/// median seconds. Exit criteria: >= 95% and median < 5 s.
public struct ReportRow: Equatable, Sendable {
  public var command: String
  public var device: DeviceKind
  public var keepPairing: Bool
  public var runs: Int
  public var successes: Int
  public var medianSeconds: Double?  // over successful runs
  public var paths: [SwitchPath: Int]

  public var successRate: Double { runs == 0 ? 0 : Double(successes) / Double(runs) }
  public var meetsExitCriteria: Bool {
    runs >= 10 && successRate >= 0.95 && (medianSeconds ?? .infinity) < 5
  }
}

public enum Report {
  public static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let s = values.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
  }

  public static func rows(_ records: [RunRecord]) -> [ReportRow] {
    struct Key: Hashable {
      let command: String
      let device: DeviceKind
      let keep: Bool
    }
    let groups = Dictionary(grouping: records) {
      Key(command: $0.command, device: $0.device, keep: $0.keepPairing)
    }
    return groups.map { key, recs in
      ReportRow(
        command: key.command, device: key.device, keepPairing: key.keep,
        runs: recs.count,
        successes: recs.filter(\.ok).count,
        medianSeconds: median(recs.filter(\.ok).map(\.seconds)),
        paths: Dictionary(grouping: recs, by: \.path).mapValues(\.count))
    }
    .sorted {
      ($0.command, $0.device.order, $0.keepPairing ? 1 : 0)
        < ($1.command, $1.device.order, $1.keepPairing ? 1 : 0)
    }
  }
}
