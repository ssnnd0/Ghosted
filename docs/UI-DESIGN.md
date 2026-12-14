# Ghosted — iPhone UI design

Status: design only. Nothing in `Sources/` has changed. `docs/ui/prototype.html` is a browser mock
(open it; toggle light/dark and 375/440 width); screenshots are `docs/ui/*.png`. SF Symbols and the
system font are approximated in the mock; the build should use UIKit system components.

## Why change
`MapShellViewController` is one screen: a grey placeholder, two text fields, three text buttons, a
slider and a monospaced checklist dump, laid out with fixed constraints. It has no navigation, the
checklist competes with the drive controls, and nothing scrolls, so large Dynamic Type clips it.

## Structure
`UITabBarController`, three tabs, each in a `UINavigationController` with a large title.

| Tab | Symbol | Purpose |
|---|---|---|
| Drive | `location.fill` | plan and run a route |
| Cameras | `camera.metering.unknown` | camera index status and import |
| Setup | `checklist` | runtime contract (iOS 17.4, Developer Mode, pairing, VPN, DDI, channel, keep-alive) |

Drive's top-right bar button will be **Places** (saved locations, GPX), opening a sheet. It is the home
for the unbuilt joystick/GPX/saved-places work, so it is left out of the mock and hidden until that exists.

## Drive
Scrolling content (`UIScrollView` + stack), so it survives Dynamic Type and 375 pt width.
1. **Map card** (`MKMapView` when available; today a placeholder) with an overlaid status chip:
   grey dot "Not spoofing", green "Spoofing · km left", red "Blocked". Camera markers red, route
   purple; planned route dashed, travelled part solid.
2. **From / To** as an inset grouped list (labels left, `.numbersAndPunctuation` fields). Footer:
   "Plans a route that steers around known ALPR cameras."
3. **Camera alert banner** (orange tint, hidden until `onAlert`): "Camera 180 m ahead". Announce it
   with `UIAccessibility.post(.announcement)`; no haptic on every update.
4. **Primary action**, 50 pt tall, full width:
   - idle/failed: filled **Start Drive** (disabled while `!canStart`)
   - streaming: **Pause/Resume** (tinted) and **End Drive** (red). End Drive asks for confirmation
     with an action sheet, because it clears the spoofed position.
5. **Speed** row (slider 0.1–50×, shown only while streaming, label `monospacedDigit`).
6. **Failure card** replaces the one-line text: red icon, the `SpoofError` message, and an
   **Open Setup** row. Plan failures keep today's rule: the fallback demo route is a visible row
   ("Use demo route") the user must tap, never automatic.

## Cameras
Inset grouped: cameras loaded, source file, alert distance (pushes a picker). **Import
cameras.geojson…** uses `UIDocumentPickerViewController`. Empty state: "No camera index. Route
avoidance and alerts are off." with the import row.

## Setup
Inset grouped list built from `RuntimeContractAudit.checklist`. Row: coloured circle symbol
(green `checkmark`, red `xmark`, orange `exclamationmark`, grey `ellipsis`), title, requirement as
secondary text. Tapping pushes the `detail` text. Header: "3 of 8 ready". Footer = the audit summary.
Pending stays grey; never shown as ready unless observed.

## Behaviour the UI needs from the app layer
Review found that the design leans on state `SpoofingSession` does not expose today. Each item is a
required change, not an assumption that it already works.
- **Progress and failures.** Expose route progress and terminal stream errors (`RouteStreamer` stops
  silently after repeated sink errors). Without this the map freezes and never reaches Blocked.
- **Alert banner lifetime.** `ProximityAlertManager` fires only when a camera enters range. The
  banner clears when the camera is passed or after a bounded time (about 10 s), not on a user action.
- **Alert distance.** The picker must pass the radius to the alert manager (rebuild on change). Until
  that is wired, show the value read-only.
- **Start gating.** Gate the Start button on "a route can be started", not `canStart`. After
  planning fails the phase stays `.ready`, so `!canStart` would block retry and the demo route.
  A failed *startup* is retryable: the button stays enabled and reads "Try again".
- **Camera import.** Importing a file reloads the index and rebuilds the planner and alert manager;
  the index is currently loaded once in the controller initialiser.
- **Setup honesty.** Checks the app has not observed stay Pending. The mock shows all eight
  checks; the ready count derives from their statuses.

## Native rules applied
- System components only; swipe-back and bar buttons untouched; no hamburger or custom footer.
- Text styles throughout (`preferredFont(forTextStyle:)`, `adjustsFontForContentSizeCategory`);
  rows self-size and wrap. Replace the fixed 13 pt monospaced fonts.
- Semantic colours (`systemGroupedBackground`, `secondarySystemGroupedBackground`, `label`,
  `secondaryLabel`, `systemRed/Orange/Green`) and one tint. Light and dark checked in the mock.
- 44 pt minimum targets; primary action in the thumb zone; safe areas via layout guides.
- Colour is never the only signal: status has an icon and text.
- VoiceOver labels on icon-only items; the status chip is one combined element.
- Reduce Motion: no animated route drawing.

## Implementation plan (not done)
1. Split `MapShellViewController` into `DriveViewController` (+ view model on `SpoofingSession`
   callbacks), `CamerasViewController`, `SetupViewController`, and a tab-bar root in `AppDelegate`.
2. Extend `Tools/IOSTypeCheck/Stubs/UIKit.swift`, which only covers today's UIKit surface; the
   type-check CI job will fail otherwise.
3. Run on a simulator or device at 375 and 440 pt, light/dark, and the largest accessibility size.

## Not verified
No Swift toolchain or iOS simulator was available, so nothing native was built or run. The mock
shows intent, not rendering fidelity.
