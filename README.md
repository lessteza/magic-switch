# magic-switch

Moves an Apple Magic Keyboard (Touch ID) and Magic Trackpad between three Macs: **MBP**, **MBA** and **MS**.
It works only on your local network, with no cloud service, telemetry or subscription. Licensed GPL-3.0.

**Status: Phase 1.** This is a command-line tool, `msw`, for testing Bluetooth switching by hand between two Macs. There is no networking and no app yet. See [PLAN.md](PLAN.md) for the design and phases.

## Build
Requires Swift 5.9+ (Command Line Tools are enough).
```bash
swift build -c release
swift run core-checks          # self-checks for the core logic
```
The binary is `.build/release/msw`. To use it on another Mac, copy that file over, or clone and build there.

## Use
```bash
msw init --name MBA
msw list                        # paired Magic devices and their addresses
msw add keyboard <address>
msw add trackpad <address>
msw status
msw release                     # on the Mac that has them
msw take                        # on the Mac that wants them
msw repair                      # reconnect without unpairing
msw report                      # Phase 1 results
```
Add `--device keyboard|trackpad` to act on one device, `--keep-pairing` to try the path that keeps the pairing, and `-v` to see each Bluetooth step.

## Safety
- `msw` only ever connects, pairs, unpairs or disconnects the two addresses in its config, its **allow-list**. Every other device, such as the Logitech mouse or AirPods, is read-only in `msw list --all` and is never acted on.
- Unpairing uses an undocumented macOS method (`-remove`) and may stop working in a future macOS. If it's missing, `msw` falls back to disconnecting.
- The first Bluetooth command asks macOS for Bluetooth permission for `msw` itself. Nothing is bypassed, and corporate device management is respected.
- If a switch leaves a device stuck: power it off and on, run `msw take` again, or plug it into the Mac with its USB-C cable.

## Files
- config: `~/Library/Application Support/magic-switch/config.json`
- run log: `~/Library/Logs/magic-switch/runs.jsonl`
