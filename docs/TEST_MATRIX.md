# Phase 1 test matrix: MBP ↔ MBA, CLI only

Goal: find out which switch path works for each device before writing networking or UI.
`msw` appends every run to `~/Library/Logs/magic-switch/runs.jsonl`. `msw report` prints the success rate and median time per command, device and mode, and marks `pass` once a row meets the exit criteria.

**Exit criteria (per device):** ≥10 runs, ≥95% ok, median < 5 s on at least one path.

## Setup (once per Mac)
```bash
msw init --name MBP            # MBA on the other one
msw list                       # copy the two addresses
msw add keyboard  <address>
msw add trackpad  <address>
msw status
```
The first Bluetooth command asks for **Bluetooth** permission for `msw`. Allow it.
Pair the keyboard and trackpad with **one** Mac first, in System Settings or with the cable. On the other Mac, `take` pairs them itself.

Keep `msw watch` running in a second Terminal tab on the receiving Mac. It prints the second each device changes state.

## Tests
Run each test ≥10 times for the keyboard and ≥10 for the trackpad. Use `--device keyboard` / `--device trackpad`, then `all` for T4. Pass `--note "T1 r3"` so the log says which run it was. Alternate direction (MBP→MBA, then MBA→MBP).

| id | steps | what we learn |
|---|---|---|
| T1 | on A: `msw release --keep-pairing` → on B: `msw take --keep-pairing` | does the reconnect-only path work? If so, pairings are preserved |
| T2 | on A: `msw release` → on B: `msw take` | the unpair/pair path that both reference apps use |
| T3 | on B only: `msw take` (A still connected) | what happens if A never releases: expect a failure; check that A keeps working |
| T4 | T2 with `--device all` | both devices in one go, keyboard first; total time |
| T5 | after T2: power-cycle the device, then `msw take` on B again | recovery when a device is stuck |
| T6 | on B: `msw repair` while connected | repair doesn't break a working link |
| T7 | Touch ID after T1 and T2 on each Mac | see `TOUCH_ID.md` |

After each run, write down anything `msw` can't see: did typing or clicking actually work, how long until the first keystroke registered, and whether a power-cycle was needed.

## Results
Paste `msw report` output from each Mac here, with the date and the macOS build.

```
(pending)
```

### Notes
| date | test | observation |
|---|---|---|
| | | |
