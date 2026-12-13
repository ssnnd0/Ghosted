# Ghosted vs. Vanish

Sources: getvanish.app listing text and its public reviews (Trustpilot, retrieved
2026-12-10), plus roundups of comparable iPhone location changers. Vanish's own site
renders client-side, so its feature list comes from those reviews and descriptions, not from
using the app. **[D]** below means read from the code, **[U]** means not verified.

| Capability | Vanish | Ghosted today | Status after this change |
|---|---|---|---|
| Actually moves the device location | Yes, no jailbreak | **Not yet verified.** Backend now written on jkcoxson/idevice (`IdeviceNativeBackend`), not yet built for iOS or run on a device **[U]** | Written; type-checked against the real header (Swift 6, Linux). Not built for iOS or run on a device. |
| Teleport to a picked place | Yes | Typed coordinates only | `Joystick.teleport(to:)`, `LocationBook` (saved places) |
| Fake a drive | Yes | Yes, with camera-aware routing and stops/turn physics | Unchanged. Ghosted's strongest feature |
| Walk / run / cycle presets | Common across the category | Driving profile only | `TravelMode` with matching `MovementProfile`s |
| Joystick | Common across the category | None | `Joystick` (pure logic; no on-screen control yet) |
| GPX import/export | Common across the category | None | `GPX` |
| Scheduled location changes | Yes (per its Trustpilot page) | None | Not built |
| Map picker | Yes | Text fields and a placeholder view | Not built |
| Avoid ALPR cameras on the route | No | Yes | Unchanged |
| Setup | Plug in, sign with an Apple ID | Pairing file, DDI, loopback VPN, sideload | Not simplified |

## What was added

All of it is in `GhostedCore`, so it is portable and has no UIKit dependency:

- `GPX.swift`: export a path as a GPX 1.1 track; parse track, route and waypoint files.
- `Joystick.swift`: `TravelMode` and a clock-free `Joystick`. Steps are capped at 5 s so a stalled app can't resume as a jump.
- `LocationBook.swift`: favourite places with upsert-by-name and a forgiving decoder.
- `Tests/GhostedTests/LocationToolsTests.swift`: 16 tests across the three.

## Not verified

There was no Swift toolchain where this was written, so **none of it has been compiled and
the tests have not been run.** Run `swift test` before merging. The app layer is untouched.

## Next, in order of value

1. Link the `IDevice` XCFramework (see XCODE.md) and prove `IdeviceNativeBackend` on a physical iPhone. Everything above it depends on that.
2. A map picker, so teleport and route endpoints aren't typed coordinates.
3. UI for the joystick, travel modes, saved places and GPX import/export (the model code is ready).
4. Scheduled changes.
