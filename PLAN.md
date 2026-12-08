# magic-switch: plan

A menu-bar utility for macOS that moves an Apple **Magic Keyboard (Touch ID)** and **Magic Trackpad** between three Macs: **MBP**, **MBA** and **MS**. Hardware details are in [`docs/HARDWARE.md`](docs/HARDWARE.md).
It runs only on the local network and has no cloud service, telemetry, or subscription.

Status: **planning only. No code yet.**

---

## 1. Reference repositories (inspected 2026-12-06)

| | Fouadktb/MagicSwitch | MegaManSec/magic-switch |
|---|---|---|
| License | **MIT** | **GPL-3.0** (fork of HoshimuraYuto/blue-switch) |
| Size | ~2.6k lines Swift, SwiftPM | ~15k+ lines Swift, Xcode project |
| UI | AppKit (NSMenu + window controllers) | SwiftUI settings + AppKit menu bar |
| macOS target | 13+ | 12+ (built with Xcode 26.5), sandboxed, App Store + notarized |
| Bluetooth switch | `closeConnection` → private `remove` (unpair) → `IOBluetoothDevicePair.start` → `openConnection`, with timeouts and polling | Same primitives, much more hardened: tracks pending pairs, retries for 10 min, has a "keep pairings" mode (off by default for Magic devices), and handles legacy PIN keyboards |
| Peer discovery | Bonjour + plain TCP | Bonjour + TCP, manual address fallback, optional BLE transport |
| Peer auth / crypto | **None.** Newline-delimited JSON in cleartext. Anyone on the LAN can trigger a switch. | **PSK pairing code**, HKDF session keys, ChaCha20-Poly1305 frames, transcript HMAC, replay counter, rate limiter |
| Sleep handling | Basic | `IORegisterForSystemPower` holds the sleep ack until release completes, reclaims on wake, hands off on laptop shutdown |
| Hotkeys | No | Yes (send / take / toggle), plus a URL scheme |
| Multi-host | Discovers many peers, but **targets one** (`targetPeerName`) | **Hard two-Mac design**: registering a second peer fails with `anotherMacRegistered`, and "the other Mac" is assumed in ~250 places |
| Outbound network | None | Sparkle update check against GitHub (would be removed) |

### What both repos show about the hardware
- A Magic Keyboard reconnects only to the **last host it bonded with**. A reliable switch therefore means **unpair on A, then pair on B**. Both apps reached this conclusion independently. MegaManSec's "switch without unpairing" mode is documented as *not working* for Magic keyboards and trackpads.
- Unpairing uses the **private** `IOBluetoothDevice` selector `remove`. There is no public API for it. It works today but could break in a future macOS release.
- Pairing (`IOBluetoothDevicePair`) and connecting (`openConnection`) are public API.

### Recommendation: a new GPL-3.0 codebase that ports MegaManSec modules selectively
- MegaManSec already has the hard, security-sensitive parts: the secure channel, pairing store, sleep monitor, hotkeys, and the hardened pair/unpair state machine. Fouad's network layer has no authentication, so we would have to rebuild it anyway.
- Forking MegaManSec as-is is a poor fit. Its two-Mac assumption runs through the stores, the protocol, and the UI, so going to three Macs would mean rewriting most of it.
- So: start a fresh, small SwiftPM/Xcode project and copy in **specific files** (SecureChannel, SleepMonitor, HotkeyManager, and parts of BluetoothPeripheralStore), keeping attribution. Then write a new **N-host coordinator**.
- **License: GPL-3.0 (decided 2026-12-07).** Copying MegaManSec code requires it, and it costs nothing for a personal tool. Ported files keep their original copyright headers plus a "modified by" note. The license text is in `LICENSE`.

### Minimal scope: what we port, and what we leave out
| Port from MegaManSec | Leave out |
|---|---|
| SecureChannel, PairingStore (Keychain), SleepMonitor, HotkeyManager (Carbon), the pair/unpair/retry logic from BluetoothPeripheralStore, RateLimiter | Sparkle/UpdateChecker, BLE transport, display and monitor-input triggers (DDC), URL scheme, battery level, mouse/headphone/AirPods types, legacy PIN keyboards, notification "ping", localization, App Store build |

The goal is **one keyboard + one trackpad, three Macs, nothing else**, in a few thousand lines of code instead of 15k.

### Devices
- The app manages a small **allow-list of devices**: the Magic Keyboard and the Magic Trackpad, identified by Bluetooth address. Each has a type (`keyboard` or `trackpad`), which only changes its label and its hotkey defaults. The switching code is the same for both.
- **Switching a Mac moves both** devices by default, one after the other with the keyboard first. Each device can also be moved on its own from the panel.
- Each device is switched independently. If one fails, the other still completes, and the panel shows which one failed.

---

## 2. Requirements → design

| Requirement | Approach |
|---|---|
| Native Swift/SwiftUI | SwiftUI `MenuBarExtra` (`.window` style, so the panel can use our own font) + one settings window. Deployment target is the latest macOS (27) on Apple silicon only, since all three Macs run it. Look and feel: see §3a |
| Three named Macs, one-click switch | The panel lists MBP, MBA and MS. A filled square marks the Mac that holds the devices, and clicking a Mac moves the keyboard and trackpad there |
| Configurable global hotkeys | One "take to this Mac" hotkey per Mac, plus "send to <Mac>" ×2. Carbon `RegisterEventHotKey`, ported from MegaManSec, which needs no Accessibility permission |
| Release on sleep | `IORegisterForSystemPower`: hold the ack, hand off to a peer or release, then ack (watchdog limit about 30 s) |
| Auto-acquire when only one authorized Mac is awake | Each Mac sends heartbeats, plus a "going to sleep / powering off" message. The coordinator takes the keyboard when it is awake with the user present and no other authorized Mac has shown signs of life for T seconds. See §4 |
| Secure local discovery + auth | Bonjour (`_magicswitch._tcp`) for discovery only, never trusted. Every message goes through the authenticated encrypted channel. See §5 |
| No cloud / telemetry / subscription | No outbound connections except to LAN peers. Sparkle and the update checker are removed. Logging is local only (`os.Logger`) |
| Preserve pairings | Try the reconnect-only path first (`openConnection` on the target). Fall back to unpair/pair only when the device refuses. Phase 1 measures which path actually works on your keyboard |
| Don't touch the Logitech mouse | It's out of scope: it has its own Easy-Switch button. A hard **allow-list** means only the keyboard and trackpad addresses are ever touched. No Bluetooth power toggles, no "disconnect all", and no other devices enumerated for action. Tests assert this |
| Recovery if switching fails | See §6 |
| No bypass of corporate management | No privileged helper, no root, no editing `bluetoothd` plists, no SIP or TCC workarounds. If MDM blocks Bluetooth pairing or Local Network, the app shows the reason and stops |

---

## 3. Architecture (target)

```
MagicSwitch.app (menu bar, LSUIElement)
├── DeviceController       // IOBluetooth per device (keyboard, trackpad): status, connect, pair, unpair(remove); allow-listed addresses only
├── PowerMonitor           // will-sleep (blocking ack), did-wake, will-power-off, screen lock/unlock, user-active
├── PeerDirectory          // 3 configured peers: id, name, public-key fingerprint, last-seen, state
├── Transport              // NWListener/NWConnection over TCP, Bonjour browse/publish
├── SecureChannel          // ported; authenticated + encrypted frames
├── Coordinator            // ownership state machine: who holds the keyboard, leases, handoff, auto-acquire
├── HotkeyManager          // ported
├── RecoveryService        // repair / re-pair / guided recovery
└── UI (SwiftUI)           // MenuBarExtra, Settings (Macs, Keyboard, Hotkeys, Pairing, Diagnostics)
msw (CLI, same core)       // phase-1 spike + scripting: status | take | release | repair | log
```

Core logic lives in a `MagicSwitchCore` library with unit tests. Bluetooth and networking sit behind protocols so the coordinator can be tested with fakes.

## 3a. UI: minimal, monospace, black on white

**Rules**
- One font: SF Mono (`.system(.body, design: .monospaced)`), with regular and bold weights only. One size for text and a smaller one for hints.
- Two colors: `#000` text and lines on `#FFF`. No accent color, no SF Symbols in the panel, no shadows, no blur. All windows are forced to `.light` appearance.
- A 1 px black rule is the only separator. Selection is shown by inverting (white text on a black bar), not by tinting.
- Status is plain words in lowercase: `here`, `free`, `asleep`, `unreachable`, `switching…`, `failed`.
- There are no animations, except that `switching…` cycles its dots.

**Menu-bar panel** (click the icon). Keys 1–3 switch while it's open, and Esc closes it:
```
┌──────────────────────────────┐
│ magic-switch                 │
├──────────────────────────────┤
│ ■ 1  MBP          here    ⌃⌥1│  ← inverted bar = hover/selection
│ □ 2  MBA          asleep  ⌃⌥2│
│ □ 3  MS           awake   ⌃⌥3│
├──────────────────────────────┤
│ keyboard   MBP   ok        → │  ← → moves just this one
│ trackpad   MBP   ok        → │
├──────────────────────────────┤
│ repair here                  │
│ settings…                ⌘,  │
│ quit                     ⌘Q  │
└──────────────────────────────┘
```
Clicking `→` on a device line opens an inline choice of the other two Macs. On failure, that device's line reads `failed: <reason>`, and recovery steps (§6) appear as extra lines under it: `retry`, `re-pair here`, `bring back to <mac>`, `plug in usb-c cable`.

**Settings window**: a single scrolling page, no tabs. It has four sections, each a bold heading followed by a rule:
`macs` (names, pair code, fingerprints) · `devices` (pick keyboard and trackpad from paired Apple devices, addresses shown) · `hotkeys` (one per Mac, to take both devices; optional per-device ones) · `behavior` (release on sleep, auto-take, shutdown rule) · and a `log` button that opens the local log in a monospace text view.

**Icons**: see `assets/icon/`.
- **App icon:** a white rounded square with a thin black border. It shows three square "Macs" in a row, the first filled black, over a monospace `_` cursor.
- **Menu-bar icon:** a template image made of the same three squares, with the filled square marking which Mac has the keyboard (`■□□` / `□■□` / `□□■`). The icon follows the keyboard; if the trackpad is somewhere else, the panel shows that. States: all outlined = free, dashed outlines = switching, and `□!□` = failed. Open `assets/icon/preview.html` to see them all. Template images turn white on a dark menu bar automatically. That is a macOS rule we keep, even though the panel itself stays black on white.

### Ownership protocol (sketch)
- There is a single logical **owner**. Each owner claim carries a monotonic **epoch** `(counter, hostID)` and is broadcast to all peers.
- Switching A → B:
  1. B asks A to release.
  2. A unpairs and replies `released(epoch+1)`.
  3. B pairs and connects, then broadcasts `owner=B`.
  4. If B fails within N s, it broadcasts `failed`, and A or the requester gets a rollback prompt (§6).
- A switch requested from C to send the keyboard A → B is just relayed: C sends the command, and A and B do the work.
- On conflict (two claims), the higher epoch wins and the loser stops trying.

---

## 4. Sleep, shutdown and auto-acquire rules

In §4 and §6, "keyboard" means **each managed device**: the keyboard and the trackpad follow the same rules.

| Event on Mac X (current owner) | Behavior |
|---|---|
| Will sleep, exactly one other peer awake | Hand off directly to it (it pairs while X holds the sleep ack) |
| Will sleep, 2 peers awake | Release only (unpair). Both peers are told it is *free*. The first one with local user activity (any input in the last 2 s, such as the built-in trackpad or keyboard, or a screen unlock) takes it. Optionally a priority order breaks ties |
| Will sleep, no peers awake | Configurable: **keep** (default, so it works on wake) or release |
| Will power off / restart | Laptop: same as sleep. Desktop: keep by default (works at the login window), matching MegaManSec's finding |
| Did wake (full wake, user present) | If the keyboard is free, or the last owner has been silent > T s and sent a sleep notice, take it |
| Dark wake / Power Nap | **Never** act. Only act after a full wake plus display on plus user activity |
| Peer silent (no heartbeat for T s) | Mark it *unreachable*, not *asleep*. Auto-acquire only on an explicit sleep or power-off notice, or long silence plus local user activity. This avoids grabbing the keyboard during a network blip |

"Only one authorized Mac awake" can be verified only from peer messages, which is why it says *if technically possible*. A Mac that loses power or crashes sends nothing. In that case the keyboard stays bonded to it until (a) the silence timeout plus local user activity, or (b) a manual take.

---

## 5. Security model
- **Pairing:** a one-time 8-character code entered on all three Macs (*Generate* on one, *Enter* on the other two). It derives a group PSK, which goes in the Keychain (this-device-only, not synced).
- **Per-host identity:** each Mac also generates a Curve25519 key in the Keychain. Public keys are exchanged under the PSK during pairing and pinned by fingerprint. Messages are signed by the sender's key, so one Mac can't impersonate another even inside the group.
- **Channel:** port MegaManSec's SecureChannel (HKDF, ChaCha20-Poly1305, transcript MAC, replay counter) with the host ID bound into the handshake.
- Bonjour TXT carries only a non-secret group tag. Unknown peers are ignored and rate-limited.
- Unpairing a Mac in the app deletes its keys. "Reset group" rotates the PSK.
- Threat model: an untrusted LAN (office or café Wi-Fi). Out of scope: local admin malware on one of your own Macs.

---

## 6. Recovery mechanism
Ordered from least to most invasive. Each step is shown in the menu with its outcome:
1. **Retry connect:** `openConnection` on this Mac, with no pairing changes.
2. **Repair here:** close and reopen the connection (Fouad's "Repair Devices").
3. **Re-pair here:** unpair locally, then pair again. Afterwards, power-cycle the keyboard when prompted.
4. **Background reacquire:** after a failed take, retry every 5 s for 10 minutes so it connects as soon as the keyboard is power-cycled (from MegaManSec).
5. **Rollback:** if the target fails, offer to bring the keyboard back to the source Mac.
6. **Last resort (always works):** connect the keyboard with its USB-C cable to the Mac you want. This pairs it immediately. It is documented in the menu's *Help*.

You can always reach the menu, because the menu itself is the recovery UI:
- **MBP and MBA** have a built-in keyboard and trackpad.
- **MS** has no built-in input. Press the Logitech mouse's Easy-Switch button to bring the mouse to MS, or plug in the keyboard's USB-C cable.
- Steps 1–6 apply to the trackpad as well.

---

## 7. Phased plan (gated: don't start the next phase until the current one passes)

### Phase 0: setup
- Create the repo skeleton (SwiftPM: `MagicSwitchCore`, `msw` CLI, later the app target) and local `swift test` with no CI. LICENSE (GPL-3.0) and icons are already in the repo.
- `docs/HARDWARE.md` is written. Phase 1 fills in the Bluetooth addresses and firmware versions.

### Phase 1: Bluetooth validation, **two Macs, CLI only**
**Status 2026-12-07:** `msw` is built, and the core self-checks pass (41). Read-only commands were smoke-tested on MBA. Real switching has not been run yet. Runbook: `docs/TEST_MATRIX.md`.
Finding: macOS kills a bare binary that touches Bluetooth unless it embeds `NSBluetoothAlwaysUsageDescription`. It also attributes the access to the launching app. `msw` therefore embeds an Info.plist and relaunches itself as its own responsible process. The menu-bar app (a real .app bundle) won't need the relaunch.

- Build `msw`: `status`, `take`, `release`, `repair`, with a `--device keyboard|trackpad|all` flag and a `--keep-pairing` flag. It has **no networking**. You run it by hand on each Mac.
- Test pair: **MBP ↔ MBA** first, since both have built-in input, so a stranded device is never a problem. MS joins in Phase 3.
- Test matrix (`docs/TEST_MATRIX.md`): ≥10 runs each, **separately for the keyboard and the trackpad**. Each run records success, time until the device works, and the pairing state afterwards on both Macs:
  - release on A → take on B (reconnect-only path)
  - release on A → take on B (unpair/pair path)
  - take on B **without** releasing on A
  - both devices together, keyboard first
  - Touch ID after each switch (see `docs/TOUCH_ID.md`)
- **Exit criteria:** ≥95% success on one path per device, median < 5 s per device.

### Phase 2: sleep, shutdown, reconnection, **two Macs**
- Add PowerMonitor plus a minimal 2-peer secure channel (port SecureChannel, Bonjour). The UI is a bare MenuBarExtra.
- Test: lid close, `pmset sleepnow`, idle sleep, dark wake, shutdown, restart, Wi-Fi off on one Mac, keyboard or trackpad powered off during a switch, a dead battery in either one, B asleep when A sleeps.
- **Exit criteria:** every row of §4 behaves as specified across 5 runs, and there is no state where the menu-based recovery (§6) fails to recover.

### Phase 3: third Mac
- PeerDirectory/Coordinator for N = 3, epochs, relay commands, the auto-acquire tie-breaking rule.
- Add **MS**. Repeat the Phase 2 matrix with three Macs, including "two awake, owner sleeps", simultaneous take requests, MS shutting down while it holds the devices, and recovering a stranded device on MS (Logitech Easy-Switch to MS, or the cable).

### Phase 4: full UI and polish
- SwiftUI settings (Macs, Keyboard, Hotkeys, Pairing, Diagnostics with an exportable local log), hotkey recorder, open-at-login (`SMAppService`), notifications on failure.
- Signing: your personal Developer ID or Apple Development certificate. Local Network on macOS 15+ requires `NSLocalNetworkUsageDescription` + `NSBonjourServices` in Info.plist.

### Phase 5: hardening
- MDM detection and messaging, Bluetooth-off and permission-denied states, and fuzzing the frame parser.

---

## 8. Risks
- **Private `remove` selector** may break in a future macOS. Mitigation: detect `responds(to:)` and fall back to the cable-pair guidance.
- **Touch ID:** see [`docs/TOUCH_ID.md`](docs/TOUCH_ID.md).
- **Managed Mac:** MDM may block Local Network, Bluetooth pairing, or unsigned apps. We will not work around it, so a managed Mac may only support the manual cable path.
- **Silent peer death** (power loss) can't be distinguished from a network blip, so auto-acquire is conservative (§4).

## 9. Open questions for you
1. ~~License~~: decided, GPL-3.0.
2. ~~Macs~~: MBP, MBA, MS, all on the latest macOS (assumed Apple silicon, not managed).
3. ~~Keyboard~~: Magic Keyboard with Touch ID, plus a Magic Trackpad.
4. ~~Logitech~~: out of scope, it uses its own Easy-Switch button.
5. When the owner sleeps and two Macs are awake: first-activity-wins, or a fixed priority order?
6. Desktop shutdown: keep the keyboard (works at the login window) or release it?
