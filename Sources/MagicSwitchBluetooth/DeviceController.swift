// magic-switch — GPL-3.0-or-later. See LICENSE.
//
// Switching approach adapted from MegaManSec/magic-switch (GPL-3.0),
// Model/Store/BluetoothPeripheralStore.swift: reconnect a bonded device
// before re-pairing, refresh a stale bond with the private `-remove`
// selector, let the unbond settle before pairing, accept the pairing
// confirmation only for a pairing we started, and abandon a pairing that
// makes no progress. Rewritten as a small synchronous API for the msw CLI.

import Foundation
import IOBluetooth
import MagicSwitchCore

public enum LinkState: String, Sendable {
  case connected
  case paired  // bonded to this Mac, not connected
  case notPaired = "not-paired"
}

public struct DeviceStatus: Sendable {
  public let device: ManagedDevice
  public let state: LinkState
}

public struct Outcome: Sendable {
  public let path: SwitchPath
  public let ok: Bool
  public let seconds: Double
  public let detail: String

  public init(path: SwitchPath, ok: Bool, seconds: Double, detail: String) {
    self.path = path
    self.ok = ok
    self.seconds = seconds
    self.detail = detail
  }
}

/// A paired device as macOS lists it. Read-only: used by `msw list` so you can
/// copy an address into the config. Nothing here acts on these devices.
public struct PairedDeviceInfo: Sendable {
  public let name: String
  public let address: String
  public let connected: Bool
}

public enum ControllerError: Error, CustomStringConvertible {
  case notAllowListed(BluetoothAddress)
  case bluetoothOff

  public var description: String {
    switch self {
    case .notAllowListed(let a): return "\(a) is not in the allow-list; refusing to touch it"
    case .bluetoothOff: return "bluetooth is off"
    }
  }
}

public struct Timing: Sendable {
  /// Whole take, including pairing and the connect after it.
  public var takeTimeout: TimeInterval = 60
  /// A running pairing with no progress callback for this long is abandoned.
  public var pairStall: TimeInterval = 20
  /// Let `-remove` settle in bluetoothd before pairing again.
  public var unbondSettle: TimeInterval = 0.5
  /// Wait for a bonded `openConnection` to show up as connected.
  public var reconnectWait: TimeInterval = 4
  /// Wait for the connection after a successful pairing.
  public var postPairConnectWait: TimeInterval = 10
  /// Wait for a release to show up as disconnected / unpaired.
  public var releaseWait: TimeInterval = 5

  public init() {}
}

/// Every IOBluetooth action in magic-switch goes through here, and every one
/// first checks the allow-list. Call from the main thread: pairing callbacks
/// arrive on the main run loop, which the waits below keep spinning.
public final class DeviceController {
  private let allowList: AllowList
  private let timing: Timing
  private let log: (String) -> Void

  public init(allowList: AllowList, timing: Timing = Timing(), log: @escaping (String) -> Void) {
    self.allowList = allowList
    self.timing = timing
    self.log = log
  }

  // MARK: - Read-only

  public static var bluetoothPoweredOn: Bool {
    IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
  }

  public static func pairedDevices() -> [PairedDeviceInfo] {
    let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    return devices.map {
      PairedDeviceInfo(
        name: $0.name ?? "(unnamed)", address: $0.addressString ?? "?",
        connected: $0.isConnected())
    }
  }

  public func status(_ device: ManagedDevice) throws -> DeviceStatus {
    let bt = try handle(device)
    return DeviceStatus(device: device, state: Self.state(of: bt))
  }

  // MARK: - Take

  /// Bring `device` to this Mac.
  /// 1. connected already → done
  /// 2. bonded here → openConnection (keeps the pairing)
  /// 3. bonded but refused, and !keepPairing → remove, settle, pair ("refresh-bond")
  /// 4. not bonded → pair, then connect
  public func take(_ device: ManagedDevice, keepPairing: Bool) throws -> Outcome {
    let clock = Clock()
    guard Self.bluetoothPoweredOn else { throw ControllerError.bluetoothOff }
    var bt = try handle(device)

    if bt.isConnected() {
      return Outcome(path: .alreadyConnected, ok: true, seconds: clock.elapsed, detail: "connected")
    }

    if bt.isPaired() {
      log("\(device.name): bonded here, openConnection")
      let result = bt.openConnection()
      log("\(device.name): openConnection -> \(Self.describe(result))")
      if waitUntil(timing.reconnectWait, { bt.isConnected() }) {
        return Outcome(path: .reconnect, ok: true, seconds: clock.elapsed, detail: "reconnected")
      }
      if keepPairing {
        return Outcome(
          path: .reconnect, ok: false, seconds: clock.elapsed,
          detail:
            "bonded but refused (\(Self.describe(result))); another Mac may hold it. "
            + "release it there, or power-cycle the device")
      }
      log("\(device.name): bonded but refused; refreshing the bond")
      guard unpair(bt, name: device.name) else {
        return Outcome(
          path: .refreshBond, ok: false, seconds: clock.elapsed,
          detail: "could not remove the stale bond")
      }
      sleep(timing.unbondSettle)
      bt = try handle(device)  // the old handle still reports the removed bond
      let paired = pairAndConnect(bt, name: device.name, clock: clock)
      return Outcome(
        path: .refreshBond, ok: paired.ok, seconds: clock.elapsed, detail: paired.detail)
    }

    let paired = pairAndConnect(bt, name: device.name, clock: clock)
    return Outcome(path: .pair, ok: paired.ok, seconds: clock.elapsed, detail: paired.detail)
  }

  // MARK: - Release

  /// Let `device` go so another Mac can take it.
  /// keepPairing → closeConnection only. Otherwise → private `-remove` (unpair),
  /// falling back to closeConnection if the selector is gone.
  public func release(_ device: ManagedDevice, keepPairing: Bool) throws -> Outcome {
    let clock = Clock()
    guard Self.bluetoothPoweredOn else { throw ControllerError.bluetoothOff }
    let bt = try handle(device)

    if keepPairing || !bt.responds(to: Self.removeSelector) {
      let fallback = !keepPairing
      if !bt.isConnected() {
        return Outcome(
          path: .alreadyReleased, ok: true, seconds: clock.elapsed,
          detail: fallback ? "not connected (remove unavailable)" : "not connected")
      }
      let result = bt.closeConnection()
      log("\(device.name): closeConnection -> \(Self.describe(result))")
      let ok = waitUntil(timing.releaseWait, { !bt.isConnected() })
      return Outcome(
        path: .closeConnection, ok: ok, seconds: clock.elapsed,
        detail: (ok ? "disconnected, still paired" : "still connected")
          + (fallback ? " (remove unavailable on this macOS)" : ""))
    }

    if !bt.isPaired() && !bt.isConnected() {
      return Outcome(path: .alreadyReleased, ok: true, seconds: clock.elapsed, detail: "not paired")
    }
    let ok = unpair(bt, name: device.name)
    return Outcome(
      path: .unpair, ok: ok, seconds: clock.elapsed,
      detail: ok ? "unpaired" : "still paired or connected")
  }

  // MARK: - Repair

  /// Close and reopen the connection without touching the pairing.
  public func repair(_ device: ManagedDevice) throws -> Outcome {
    let clock = Clock()
    guard Self.bluetoothPoweredOn else { throw ControllerError.bluetoothOff }
    let bt = try handle(device)
    guard bt.isPaired() else {
      return Outcome(
        path: .repair, ok: false, seconds: clock.elapsed,
        detail: "not paired with this Mac; use take")
    }
    if bt.isConnected() {
      log("\(device.name): closeConnection -> \(Self.describe(bt.closeConnection()))")
      _ = waitUntil(timing.releaseWait, { !bt.isConnected() })
      sleep(1)
    }
    log("\(device.name): openConnection -> \(Self.describe(bt.openConnection()))")
    let ok = waitUntil(timing.postPairConnectWait, { bt.isConnected() })
    return Outcome(
      path: .repair, ok: ok, seconds: clock.elapsed,
      detail: ok ? "reconnected" : "did not reconnect; power-cycle the device")
  }

  // MARK: - Internals

  private static let removeSelector = Selector(("remove"))

  /// The one way to get an IOBluetoothDevice: allow-listed addresses only.
  private func handle(_ device: ManagedDevice) throws -> IOBluetoothDevice {
    guard allowList.permits(device.address) else {
      throw ControllerError.notAllowListed(device.address)
    }
    guard let bt = IOBluetoothDevice(addressString: device.address.value),
      allowList.permits(raw: bt.addressString)
    else {
      throw ControllerError.notAllowListed(device.address)
    }
    return bt
  }

  private static func state(of bt: IOBluetoothDevice) -> LinkState {
    if bt.isConnected() { return .connected }
    if bt.isPaired() { return .paired }
    return .notPaired
  }

  private func unpair(_ bt: IOBluetoothDevice, name: String) -> Bool {
    guard allowList.permits(raw: bt.addressString) else { return false }
    guard bt.responds(to: Self.removeSelector) else {
      log("\(name): -remove unavailable on this macOS")
      return false
    }
    log("\(name): -remove")
    _ = bt.perform(Self.removeSelector)
    return waitUntil(timing.releaseWait, { !bt.isPaired() && !bt.isConnected() })
  }

  private func pairAndConnect(
    _ bt: IOBluetoothDevice, name: String, clock: Clock
  ) -> (ok: Bool, detail: String) {
    guard allowList.permits(raw: bt.addressString) else { return (false, "not allow-listed") }
    guard let pair = IOBluetoothDevicePair(device: bt) else {
      return (false, "could not create pairing; power-cycle the device")
    }
    let delegate = PairDelegate(name: name, log: log)
    pair.delegate = delegate
    let started = pair.start()
    log("\(name): pair start -> \(Self.describe(started))")
    guard started == kIOReturnSuccess else {
      return (false, "pairing did not start (\(Self.describe(started)))")
    }

    while delegate.finished == nil {
      if clock.elapsed > timing.takeTimeout {
        pair.stop()
        return (false, "timed out after \(Int(timing.takeTimeout))s")
      }
      if Date().timeIntervalSince(delegate.lastProgress) > timing.pairStall {
        pair.stop()
        return (false, "pairing stalled; is the device on and released by the other Mac?")
      }
      if delegate.pinRequested {
        pair.stop()
        return (false, "device asked for a PIN; magic devices should not. not supported")
      }
      sleep(0.1)
    }
    pair.delegate = nil

    guard let result = delegate.finished, result == kIOReturnSuccess else {
      return (false, "pairing failed (\(Self.describe(delegate.finished ?? -1)))")
    }
    if !bt.isConnected() {
      log("\(name): paired; openConnection -> \(Self.describe(bt.openConnection()))")
    }
    let ok = waitUntil(timing.postPairConnectWait, { bt.isConnected() })
    return (ok, ok ? "paired and connected" : "paired but not connected; try repair")
  }

  /// Spin the main run loop (pairing callbacks need it) until `condition`
  /// holds or `timeout` passes.
  private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if condition() { return true }
      sleep(0.1)
    }
    return condition()
  }

  private func sleep(_ seconds: TimeInterval) {
    let until = Date().addingTimeInterval(seconds)
    if !RunLoop.current.run(mode: .default, before: until) {
      Thread.sleep(until: until)  // no input sources: plain sleep, no busy loop
    }
  }

  static func describe(_ r: IOReturn) -> String {
    r == kIOReturnSuccess ? "ok" : String(format: "0x%08x", UInt32(bitPattern: r))
  }
}

private struct Clock {
  let start = Date()
  var elapsed: Double { Date().timeIntervalSince(start) }
}

/// Delegate for one pairing we started. Accepts the numeric confirmation
/// (Magic devices pair with "just works" / confirmation, no PIN).
private final class PairDelegate: NSObject, IOBluetoothDevicePairDelegate {
  let name: String
  let log: (String) -> Void
  private(set) var finished: IOReturn?
  private(set) var lastProgress = Date()
  private(set) var pinRequested = false

  init(name: String, log: @escaping (String) -> Void) {
    self.name = name
    self.log = log
  }

  private func progress(_ step: String) {
    lastProgress = Date()
    log("\(name): pairing \(step)")
  }

  func devicePairingStarted(_ sender: Any!) { progress("started") }
  func devicePairingConnecting(_ sender: Any!) { progress("connecting") }
  func devicePairingConnected(_ sender: Any!) { progress("connected") }

  func deviceSimplePairingComplete(_ sender: Any!, status: BluetoothHCIEventStatus) {
    progress("simple pairing complete (status \(status))")
  }

  func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
    progress("confirmation \(numericValue): accept")
    (sender as? IOBluetoothDevicePair)?.replyUserConfirmation(true)
  }

  func devicePairingPINCodeRequest(_ sender: Any!) {
    progress("PIN requested")
    pinRequested = true
  }

  func devicePairingFinished(_ sender: Any!, error: IOReturn) {
    progress("finished -> \(DeviceController.describe(error))")
    finished = error
  }
}
