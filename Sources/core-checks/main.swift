// magic-switch — GPL-3.0-or-later. See LICENSE.
//
// Self-checks for MagicSwitchCore. The Command Line Tools ship no XCTest;
// once Xcode is installed these can move to a test target.
// Run: swift run core-checks

import Foundation
import MagicSwitchCore

var failures = 0
var passes = 0

func check(_ condition: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
  if condition() {
    passes += 1
  } else {
    failures += 1
    print("FAIL  line \(line): \(what)")
  }
}

func addr(_ s: String) -> BluetoothAddress { BluetoothAddress(s)! }

// MARK: BluetoothAddress

check(BluetoothAddress("AA:BB:CC:DD:EE:FF")?.value == "aa-bb-cc-dd-ee-ff", "colon form normalises")
check(BluetoothAddress("aa-bb-cc-dd-ee-ff")?.value == "aa-bb-cc-dd-ee-ff", "dash form kept")
check(BluetoothAddress("aabbccddeeff")?.value == "aa-bb-cc-dd-ee-ff", "bare hex accepted")
check(BluetoothAddress("aa:bb:cc:dd:ee") == nil, "too short refused")
check(BluetoothAddress("aa:bb:cc:dd:ee:ff:00") == nil, "too long refused")
check(BluetoothAddress("zz:bb:cc:dd:ee:ff") == nil, "non-hex refused")
check(BluetoothAddress("aa:bb-cc:dd:eeff") == nil, "mixed partial separators refused")
check(BluetoothAddress("") == nil, "empty refused")

// MARK: AllowList: the Logitech guard

let kb = ManagedDevice(kind: .keyboard, name: "Magic Keyboard", address: addr("11:11:11:11:11:11"))
let tp = ManagedDevice(kind: .trackpad, name: "Magic Trackpad", address: addr("22:22:22:22:22:22"))
let mouse = addr("33:33:33:33:33:33")
var config = Config(hostName: "MBP")
try! config.set(tp)
try! config.set(kb)
let allow = config.allowList
check(allow.permits(kb.address), "keyboard allowed")
check(allow.permits(tp.address), "trackpad allowed")
check(!allow.permits(mouse), "unlisted (mouse) refused")
check(allow.permits(raw: "11-11-11-11-11-11"), "raw IOBluetooth string allowed")
check(!allow.permits(raw: nil), "nil raw refused")
check(!allow.permits(raw: "garbage"), "garbage raw refused")
check(!AllowList([]).permits(kb.address), "empty allow-list refuses everything")

// MARK: Config

check(config.devices.map(\.kind) == [.keyboard, .trackpad], "devices kept keyboard-first")
check(config.devices(for: .all).map(\.kind) == [.keyboard, .trackpad], "all = keyboard, trackpad")
check(config.devices(for: .only(.trackpad)) == [tp], "only trackpad")
check(DeviceSelection("all") == .all, "parse all")
check(DeviceSelection("keyboard") == .only(.keyboard), "parse keyboard")
check(DeviceSelection("mouse") == nil, "mouse is not a device kind")

var replaced = config
let kb2 = ManagedDevice(kind: .keyboard, name: "KB2", address: addr("44:44:44:44:44:44"))
try! replaced.set(kb2)
check(replaced.devices.count == 2 && replaced.devices[0] == kb2, "set replaces same kind")

var clash = config
do {
  try clash.set(ManagedDevice(kind: .keyboard, name: "x", address: tp.address))
  check(false, "same address for two kinds must throw")
} catch {
  check(error as? ConfigError == .duplicateAddress(tp.address), "duplicate address error")
}
check(clash == config, "failed set leaves config unchanged")

let roundTrip = try! Config.decode(try! config.encoded())
check(roundTrip == config, "config JSON round-trip")

let dupJSON = """
  {"hostName":"MS","devices":[
   {"kind":"keyboard","name":"a","address":"11:11:11:11:11:11"},
   {"kind":"keyboard","name":"b","address":"22:22:22:22:22:22"}]}
  """
check((try? Config.decode(Data(dupJSON.utf8))) == nil, "two keyboards rejected")
let badAddr = #"{"hostName":"MS","devices":[{"kind":"keyboard","name":"a","address":"nope"}]}"#
check((try? Config.decode(Data(badAddr.utf8))) == nil, "bad address rejected")
let mouseKind = #"{"hostName":"MS","devices":[{"kind":"mouse","name":"a","address":"11:11:11:11:11:11"}]}"#
check((try? Config.decode(Data(mouseKind.utf8))) == nil, "mouse kind rejected")

var removed = config
removed.remove(.keyboard)
check(removed.devices == [tp], "remove keyboard")

// MARK: RunLog + Report

func rec(_ cmd: String, _ kind: DeviceKind, _ ok: Bool, _ s: Double, _ path: SwitchPath = .pair,
         keep: Bool = false) -> RunRecord {
  RunRecord(time: Date(timeIntervalSince1970: 1_800_000_000), host: "MBA", command: cmd,
            device: kind, keepPairing: keep, path: path, ok: ok, seconds: s, detail: "")
}

let r1 = rec("take", .keyboard, true, 3.2, .reconnect)
let parsed = RunLog.parse(try! RunLog.line(r1) + Data("not json\n".utf8) + (try! RunLog.line(r1)))
check(parsed == [r1, r1], "run log parses lines, skips junk")

check(Report.median([]) == nil, "median empty")
check(Report.median([3]) == 3, "median one")
check(Report.median([5, 1, 3]) == 3, "median odd")
check(Report.median([4, 1, 3, 2]) == 2.5, "median even")

var passing = (0..<19).map { _ in rec("take", .keyboard, true, 3) }
passing.append(rec("take", .keyboard, false, 60))
var slow = (0..<10).map { _ in rec("take", .trackpad, true, 7) }
slow.append(rec("release", .trackpad, true, 0.4, .unpair))
let rows = Report.rows(passing + slow)
check(rows.count == 3, "grouped by command+device+mode")
let kbRow = rows.first { $0.command == "take" && $0.device == .keyboard }!
check(kbRow.runs == 20 && kbRow.successes == 19, "kb counts")
check(kbRow.medianSeconds == 3, "median over successes only")
check(kbRow.meetsExitCriteria, "19/20 at 3s passes")
let tpRow = rows.first { $0.command == "take" && $0.device == .trackpad }!
check(!tpRow.meetsExitCriteria, "median 7s fails")
let few = Report.rows((0..<9).map { _ in rec("take", .keyboard, true, 1) })[0]
check(!few.meetsExitCriteria, "fewer than 10 runs fails")
let keepRows = Report.rows([rec("take", .keyboard, true, 1, keep: true), rec("take", .keyboard, true, 1)])
check(keepRows.count == 2, "keep-pairing and unpair modes reported separately")

// MARK: Result

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
