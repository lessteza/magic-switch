# Hardware

As of 2026-12-07. Models and versions are assumptions until checked on each Mac.

| id | name | kind | chip | macOS | managed |
|---|---|---|---|---|---|
| 1 | MBP | MacBook Pro (laptop, built-in keyboard + trackpad) | Apple silicon | latest (27) | assumed no |
| 2 | MBA | MacBook Air (laptop, built-in keyboard + trackpad) | Apple silicon | latest (27) | assumed no |
| 3 | MS | Mac Studio (desktop, no built-in input) | Apple silicon | latest (27) | assumed no |

## Peripherals switched by magic-switch
| device | notes |
|---|---|
| Magic Keyboard with Touch ID | Touch ID works on all three Macs (all Apple silicon). See `TOUCH_ID.md` |
| Magic Trackpad | Switched together with the keyboard by default; can also be moved on its own |

## Out of scope
| device | why |
|---|---|
| Logitech mouse | Has its own Easy-Switch button. magic-switch never reads, connects or unpairs it. Only the two allow-listed Bluetooth addresses above are ever touched |

## What this means for the design
- **MS is the only Mac without built-in input.** If a switch strands the keyboard and trackpad there, recovery is the Logitech mouse (switched to MS with its button) or a USB-C cable. On MBP and MBA, the built-in keyboard and trackpad are always there as a fallback.
- **MBP and MBA sleep on lid close**, which is the most common "release" event. MS sleeps on idle or shuts down. It follows the desktop shutdown rule (keep by default).
- Bluetooth addresses get filled in during Phase 1 (`msw status`).
