# Touch ID limitations (Magic Keyboard with Touch ID)

Status: **expectations to verify in Phase 1/2, not confirmed facts.** Each item gets a ✅/❌ and a date once tested on your hardware.

## What we expect
1. **Apple silicon only.** Touch ID on the Magic Keyboard works only with Apple silicon Macs. MBP, MBA and MS are all Apple silicon, so this shouldn't limit us. MBP and MBA also have their own built-in Touch ID, which keeps working whatever happens to the keyboard.
2. **Fingerprints live on the Mac, not the keyboard.** Each Mac's Secure Enclave holds its own enrolled fingerprints. Every Mac needs its own enrollment in System Settings → Touch ID & Password.
3. **Secure pairing per Mac.** Touch ID relies on a secure link between the keyboard and the Mac's Secure Enclave, set up when the keyboard is paired. An unpair/re-pair switch (§1 of PLAN.md) may break that link, so Touch ID could stop working or need setup again after each switch.
4. **Cable pairing may be required.** Apple's guidance is to connect the keyboard by cable for the first pairing. Bluetooth-only re-pairing done by `IOBluetoothDevicePair` *might* give typing but not Touch ID.
5. **Login window / FileVault.** Touch ID is not accepted after a restart (a password is required). It also can't help before the keyboard is connected at the login window.
6. **No app control.** No public or private API lets this app enroll, transfer, or repair Touch ID, and we won't try. Anything here is observation only.

MS matters most here, because the keyboard's sensor is its only Touch ID.

## Tests to run (Phase 1 on MBP ↔ MBA, then Phase 3 with MS)
| # | Scenario | Typing OK | Touch ID OK | Notes |
|---|---|---|---|---|
| T1 | Initial cable pairing on Mac A | | | |
| T2 | Switch A→B via reconnect-only path | | | |
| T3 | Switch A→B via unpair/pair path | | | |
| T4 | Switch back B→A (unpair/pair) | | | |
| T5 | After T4: does Touch ID on A need re-setup? | | | |
| T6 | Cable plug-in on B after a Bluetooth switch: does it restore Touch ID? | | | |
| T7 | Sleep/wake on owner: Touch ID still works? | | | |

## Possible outcomes and what we'd do
- **Touch ID survives Bluetooth re-pairing:** nothing to do.
- **Touch ID breaks after Bluetooth re-pairing but a cable fixes it:** the app shows a "plug in once to restore Touch ID" hint after a switch, and prefers the reconnect-only path where it works.
- **Touch ID needs re-setup after every switch:** document it as a known limitation, and offer a per-Mac option to accept "typing-only" switching.
