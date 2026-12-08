// magic-switch — GPL-3.0-or-later. See LICENSE.
//
// msw: Phase-1 CLI. Run by hand on each Mac to validate Bluetooth switching
// before any networking or UI exists. Every take/release/repair appends one
// line per device to ~/Library/Logs/magic-switch/runs.jsonl; `msw report`
// summarises it against the Phase-1 exit criteria.

import Foundation
import MagicSwitchBluetooth
import MagicSwitchCore

let usage = """
  msw: move a magic keyboard / trackpad to or from this mac (phase-1 test tool)

  setup
    msw init --name <MBP|MBA|MS>         create config for this mac
    msw list [--all]                     paired devices (magic only unless --all)
    msw add <keyboard|trackpad> <addr> [--name <text>]
    msw remove <keyboard|trackpad>

  switching   (--device all|keyboard|trackpad, default all)
    msw status  [--device d]
    msw take    [--device d] [--keep-pairing] [--note <text>]
    msw release [--device d] [--keep-pairing] [--note <text>]
    msw repair  [--device d] [--note <text>]
    msw watch   [--device d]             print state changes until ctrl-c

  results
    msw report                           success rate + median per command/device
    msw log                              path of the run log

  -v  verbose bluetooth steps on stderr
  """

// MARK: - Args

struct Args {
  var positional: [String] = []
  var options: [String: String] = [:]
  var flags: Set<String> = []

  init(_ argv: [String]) {
    let valued: Set<String> = ["--device", "--note", "--name"]
    var i = 0
    while i < argv.count {
      let a = argv[i]
      if valued.contains(a), i + 1 < argv.count {
        options[a] = argv[i + 1]
        i += 2
      } else if a.hasPrefix("-") {
        flags.insert(a)
        i += 1
      } else {
        positional.append(a)
        i += 1
      }
    }
  }
}

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ d: String) { description = d }
}

let args = Args(Array(CommandLine.arguments.dropFirst()))
let verbose = args.flags.contains("-v") || args.flags.contains("--verbose")

func stamp() -> String {
  let f = DateFormatter()
  f.dateFormat = "HH:mm:ss.SSS"
  return f.string(from: Date())
}

func debug(_ s: String) {
  if verbose { FileHandle.standardError.write(Data("\(stamp())  \(s)\n".utf8)) }
}

func pad(_ s: String, _ n: Int) -> String {
  s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
}

func loadConfig() throws -> Config { try Config.load() }

func selection() throws -> DeviceSelection {
  let raw = args.options["--device"] ?? "all"
  guard let s = DeviceSelection(raw) else {
    throw Failure("unknown --device \(raw); use all, keyboard or trackpad")
  }
  return s
}

func selectedDevices(_ config: Config) throws -> [ManagedDevice] {
  let devices = config.devices(for: try selection())
  guard !devices.isEmpty else {
    throw Failure("no matching device in config. run: msw list, then msw add <kind> <addr>")
  }
  return devices
}

// MARK: - Commands

func cmdInit() throws {
  guard let name = args.options["--name"], !name.isEmpty else {
    throw Failure("msw init --name <MBP|MBA|MS>")
  }
  var config = (try? Config.load()) ?? Config(hostName: name)
  config.hostName = name
  try config.save()
  print("config  \(Config.defaultURL.path)")
  print("host    \(name)")
}

func cmdList() {
  let all = args.flags.contains("--all")
  let allow = (try? loadConfig())?.allowList
  let rows = DeviceController.pairedDevices().filter {
    all || $0.name.lowercased().contains("magic")
  }
  if rows.isEmpty {
    print(all ? "no paired devices" : "no paired magic devices (try --all)")
    return
  }
  for d in rows {
    let managed = allow?.permits(raw: d.address) == true ? "managed" : ""
    print(
      "\(pad(d.address, 19))\(pad(d.connected ? "connected" : "paired", 11))"
        + "\(pad(managed, 9))\(d.name)")
  }
}

func cmdAdd() throws {
  guard args.positional.count >= 3, let kind = DeviceKind(rawValue: args.positional[1]) else {
    throw Failure("msw add <keyboard|trackpad> <address> [--name <text>]")
  }
  guard let address = BluetoothAddress(args.positional[2]) else {
    throw Failure("not a bluetooth address: \(args.positional[2])")
  }
  var config = try loadConfig()
  let known = DeviceController.pairedDevices().first {
    BluetoothAddress($0.address) == address
  }
  let name = args.options["--name"] ?? known?.name ?? "Magic \(kind.rawValue.capitalized)"
  try config.set(ManagedDevice(kind: kind, name: name, address: address))
  try config.save()
  print("\(pad(kind.rawValue, 10))\(pad(address.value, 19))\(name)")
  if known == nil { print("note: not paired with this mac yet; take will pair it") }
}

func cmdRemove() throws {
  guard args.positional.count >= 2, let kind = DeviceKind(rawValue: args.positional[1]) else {
    throw Failure("msw remove <keyboard|trackpad>")
  }
  var config = try loadConfig()
  config.remove(kind)
  try config.save()
  print("removed \(kind.rawValue) (config only; bluetooth untouched)")
}

func controller(_ config: Config) -> DeviceController {
  DeviceController(allowList: config.allowList, log: debug)
}

func cmdStatus() throws {
  let config = try loadConfig()
  let c = controller(config)
  let devices = try selectedDevices(config)
  print("host  \(config.hostName)   bluetooth \(DeviceController.bluetoothPoweredOn ? "on" : "off")")
  for d in devices {
    let s = try c.status(d)
    print("\(pad(d.kind.rawValue, 10))\(pad(s.state.rawValue, 12))\(pad(d.address.value, 19))\(d.name)")
  }
}

/// take / release / repair: one record per device, keyboard first.
func cmdSwitch(_ command: String) throws -> Bool {
  let config = try loadConfig()
  let c = controller(config)
  let keep = args.flags.contains("--keep-pairing")
  var allOK = true
  for d in try selectedDevices(config) {
    let outcome: Outcome
    do {
      switch command {
      case "take": outcome = try c.take(d, keepPairing: keep)
      case "release": outcome = try c.release(d, keepPairing: keep)
      default: outcome = try c.repair(d)
      }
    } catch {
      outcome = Outcome(path: .none, ok: false, seconds: 0, detail: String(describing: error))
    }
    allOK = allOK && outcome.ok
    print(
      "\(pad(d.kind.rawValue, 10))\(pad(outcome.ok ? "ok" : "failed", 8))"
        + "\(pad(String(format: "%.1fs", outcome.seconds), 8))"
        + "\(pad(outcome.path.rawValue, 18))\(outcome.detail)")
    let record = RunRecord(
      time: Date(), host: config.hostName, command: command, device: d.kind,
      keepPairing: command == "repair" ? false : keep, path: outcome.path, ok: outcome.ok,
      seconds: (outcome.seconds * 100).rounded() / 100, detail: outcome.detail,
      note: args.options["--note"])
    do { try RunLog.append(record) } catch { debug("run log write failed: \(error)") }
  }
  return allOK
}

func cmdWatch() throws {
  let config = try loadConfig()
  let c = controller(config)
  let devices = try selectedDevices(config)
  var last: [DeviceKind: LinkState] = [:]
  print("watching \(devices.map(\.kind.rawValue).joined(separator: ", ")) on \(config.hostName). ctrl-c to stop")
  while true {
    for d in devices {
      let state = (try? c.status(d))?.state
      if let state, last[d.kind] != state {
        print("\(stamp())  \(pad(d.kind.rawValue, 10))\(state.rawValue)")
        last[d.kind] = state
      }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
  }
}

func cmdReport() {
  let records = RunLog.read()
  guard !records.isEmpty else {
    print("no runs yet in \(RunLog.defaultURL.path)")
    return
  }
  print(
    "\(pad("command", 9))\(pad("device", 10))\(pad("mode", 8))\(pad("runs", 6))"
      + "\(pad("ok", 7))\(pad("median", 8))\(pad("exit", 6))paths")
  for r in Report.rows(records) {
    let paths = r.paths.sorted { $0.key.rawValue < $1.key.rawValue }
      .map { "\($0.key.rawValue)×\($0.value)" }.joined(separator: " ")
    print(
      "\(pad(r.command, 9))\(pad(r.device.rawValue, 10))\(pad(r.keepPairing ? "keep" : "unpair", 8))"
        + "\(pad(String(r.runs), 6))\(pad(String(format: "%.0f%%", r.successRate * 100), 7))"
        + "\(pad(r.medianSeconds.map { String(format: "%.1fs", $0) } ?? "-", 8))"
        + "\(pad(r.meetsExitCriteria ? "pass" : "-", 6))\(paths)")
  }
  print("exit = ≥10 runs, ≥95% ok, median < 5s (phase 1)")
}

// MARK: - Main

if !["help", "log", "report", "init", "remove", nil].contains(args.positional.first) {
  Responsibility.becomeResponsibleForSelf()  // only commands that touch Bluetooth
}

do {
  var ok = true
  switch args.positional.first {
  case "init": try cmdInit()
  case "list": cmdList()
  case "add": try cmdAdd()
  case "remove": try cmdRemove()
  case "status": try cmdStatus()
  case "take", "release", "repair": ok = try cmdSwitch(args.positional[0])
  case "watch": try cmdWatch()
  case "report": cmdReport()
  case "log": print(RunLog.defaultURL.path)
  case nil, "help": print(usage)
  default:
    print(usage)
    exit(64)
  }
  exit(ok ? 0 : 1)
} catch {
  FileHandle.standardError.write(Data("msw: \(error)\n".utf8))
  exit(1)
}
