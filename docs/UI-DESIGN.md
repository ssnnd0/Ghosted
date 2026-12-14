# Ghosted — iPhone UI design

Status: design only. Nothing in `Sources/` has changed. `docs/ui/prototype.html` is a browser mock
(toggle light/dark and 375/440 pt); screenshots are `docs/ui/*.png`. SF Symbols and the system font
are approximated in the mock; the build uses UIKit system components.

Direction: map-first, Apple/Google Maps ergonomics, with camera exposure given the same weight as
travel time. Adapted for a native iPhone app (points, sheets with detents, Dynamic Type, 44 pt
targets) rather than a web viewport.

## Structure
`UITabBarController`, two tabs:

| Tab | Symbol | Purpose |
|---|---|---|
| Map | `map` | explore cameras, compare routes, drive |
| Setup | `checklist` | runtime contract, camera data import, Privacy & data |

The map is full-bleed under translucent floating controls. Work happens in one bottom sheet
(`UISheetPresentationController`, detents: small / medium / large) so the map stays visible.
Drive mode is a full-screen cover without the tab bar.

## Screens
1. **Map (idle).** Floating From/To card at the top (From defaults to the current simulated or real
   spot). Filter chips: All cameras, Buffer zones, Saved. Right-side 44 pt buttons: recenter, map
   style (Standard, Dark, Satellite via `MKMapView` configurations). Privacy pill "Local only · No
   account" bottom-left, opens Privacy & data. Sheet: "Plan a drive" → **Compare routes**.
2. **Route comparison** (sheet, medium detent). Up to three cards: **Fastest**, **Balanced**,
   **Lowest exposure**. Each card: name, time in large tabular digits, delta (`+9 min`), distance,
   and a camera badge (`4 cameras`, `1 unavoidable`). Tapping a card or its polyline selects it;
   selected route in the tint colour, alternatives grey. **Avoid within** slider (25–1000 m,
   `AppSettings.radiusRange`) re-plans and shows the time cost. A one-line coverage disclaimer
   stays visible. **Start Drive**.
3. **Drive mode** (full-screen cover). Top banner: remaining distance, route name, arrival time.
   Amber proximity card "Camera in 400 ft · route passes 190 m away", dismissed once passed or
   after ~10 s, announced to VoiceOver. Bottom card: time left, distance left, cameras passed,
   simulation speed. **Pause** and **End Drive** (red, confirms in an action sheet because it
   restores real GPS). No turn-by-turn: see dependencies.
4. **Camera inspector** (sheet on pin tap). ID, facing, coordinates, source (DeFlock/OSM
   community), last seen if present. Actions: **Avoid near here**, **Report** (opens the source
   site), plus the disclaimer.
5. **Blocked / plan failed.** Sheet shows the `SpoofError` reason, **Open Setup**, the explicit
   **Use demo route** row, and **Try again** (startup failures are retryable).
6. **Setup.** All eight `RuntimeContractAudit` checks, unobserved ones Pending. Camera index row
   (count, import via document picker). **Privacy & data** row: local-only storage, no account,
   no route or telemetry logging, which hosts are contacted (the routing server).

## Trust states
- **Unavoidable cameras:** a calm badge ("1 unavoidable camera"), never an empty or error state.
- **Coverage disclaimer:** on route comparison and the inspector.
- **Buffer trade-off:** the slider shows the time cost of a wider buffer.
- **No camera index:** comparison collapses to one route with "Camera avoidance is off" and an
  import action.
- **Offline:** routing needs the network; say so in the sheet instead of spinning.

## Visual system
- Semantic colours with light and dark values. One tint (blue) for the selected route and actions;
  grey for alternatives; **amber for cameras and proximity alerts**. Red only for errors and End
  Drive, so it keeps meaning.
- Map base desaturated so routes and pins stand out. Dark map by default in Drive mode.
- Tabular digits for times, distances and countdowns. Text styles everywhere; large sizes wrap.
- 44 pt minimum targets; primary actions at the bottom in thumb reach.
- Status never by colour alone. VoiceOver labels on icon buttons and pins. Reduce Motion: no
  animated route drawing.

## Dependencies on the app layer (required, not present today)
- **Route options.** `RoutePlanner.plan` returns one route. Comparison needs it to return the
  fastest provider candidate, the `AvoidanceRouter` result, and a balanced pick (fewest exposure
  hits among the provider's alternatives), each scored with `ExposureAnalyzer`.
- **Turn-by-turn.** `RouteCandidate` has no maneuvers or speed limits, so Drive mode shows progress,
  not turns. Turn banners would need step data from the routing provider.
- **Progress and failures.** Expose route progress and terminal stream errors (`RouteStreamer` stops
  silently after repeated sink errors), or the map freezes and never shows Blocked.
- **Map.** The app has no map view yet; this design needs `MKMapView` (or MapLibre) in the app target.
- **Alert lifetime and distance.** Clear the alert when passed; pass `alertRadiusMeters` to
  `ProximityAlertManager` and rebuild it on change.
- **Start gating.** Gate Start on "a route can be started", not `canStart` (after a plan failure
  the phase stays `.ready`).
- **Camera import.** Reload the index and rebuild the planner and alert manager after import.

## Implementation plan (not done)
1. Map tab: `MapViewController` with `MKMapView` and a sheet controller; Drive mode as a modal.
2. `RoutePlanner.compare(from:to:)` returning scored options; tests in GhostedCore.
3. Setup tab from the existing audit, plus Privacy & data.
4. Extend `Tools/IOSTypeCheck/Stubs/UIKit.swift` (and a MapKit stub) or the type-check job fails.
5. Check on a simulator or device at 375 and 440 pt, light/dark, largest accessibility size.

## Not verified
No Swift toolchain or iOS simulator was available here, so nothing native was built or run.
