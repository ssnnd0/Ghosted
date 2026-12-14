# Ghosted — iPhone UI design (final)

Status: **final design**, not built. Nothing in `Sources/` has changed.
- Mock: `docs/ui/final.html` (open in a browser). Stills: `docs/ui/final-1.png` … `final-6.png`, and
  `final-all.png` for all six together.
- Earlier explorations (single-sheet flow, five directions, first mocks) are in `docs/ui/explorations/`
  for reference only.
- Map content in the mock is illustrative. The real app draws it with `MKMapView`.

Direction: **planning from Google Maps, driving from Apple Maps**, with camera exposure given the
same weight as travel time. Type is one step smaller than default: Subheadline/Footnote styles for
body and secondary text. Dynamic Type still applies.

## Reference: Apple Maps and Google Maps
- **Google Maps (planning):** a white From/To card with a swap button, and round floating buttons
  on the right. Every route option stays on the map with a time bubble. A bottom sheet has tabs,
  a large coloured travel time, and blue Start/Preview pills. Pulled up, the sheet shows detail
  sections: a traffic chart by hour, then the steps. The Navigation SDK adds a vertical trip
  progress bar showing traffic.
- **Apple Maps (driving):** a dark banner flush with the top edge, with a big maneuver icon, a large
  distance and the street name. A road-sign-style speed limit sits on the left, round controls on
  the right. A 3D tilted map with building footprints, and a slim bottom bar showing arrival · min ·
  distance.

## Structure
Two tabs: **Map** and **Setup**. The map is full-bleed, and all Map-tab work happens in one bottom
sheet with detents. Drive is a full-screen cover without the tab bar.

## Screens (final)
1. **Explore.** "Where to?" search card with a profile button. Filter chips: Cameras, Buffers,
   Saved, Home. Layers/recenter stack. "Local only · No account" pill. A Nearby sheet lists Home,
   Office and the nearest camera. The map shows buildings, parks, the river, street labels, POIs,
   and camera pins with view cones.
2. **Plan.** Google-style From/To card with swap. All three routes are drawn on real streets with
   time bubbles ("31 min · 1 📷"). The sheet has a Drive header, tabs **Fastest / Balanced /
   Private** (with times), a large green time, a delta and arrival, a camera summary (1 unavoidable
   · avoids 2 · 150 m buffer), and **Start**, Preview, Details.
3. **Route details** (sheet pulled up). Exposure chart along the route (Google's traffic chart
   reused for cameras), a camera list (unavoidable vs avoided by detour), then steps. Buffer
   circles are drawn on the map.
4. **Drive.** Apple-style dark top banner with the next maneuver ("1.2 km · Right onto W 48th St")
   and an amber strip for the next camera ("Camera in 1.4 km · W 57th St · passes 15 m"). A
   "Cameras ahead" road-sign badge sits at top left. On the right: route options, voice, report
   camera. A vertical trip progress bar runs from current position to destination, with amber
   camera markers (grey once passed). The 3D tilted, heading-up map has a current-street label.
   The bottom bar shows arrival · min · km · cameras and a red **End**.
5. **Drive at night.** The same screen on the dark map palette.
6. **Camera inspector.** Tapping a pin enlarges it and opens a sheet: type, location, facing,
   **Avoid near here** / Report / Share, on-route status, source, last confirmed, and the
   coverage disclaimer.

Not in the mock but still part of the design: Setup (runtime checklist, camera data, Privacy &
data) and blocked/failed states (reason, Open Setup, explicit demo route, Try again). See
`docs/ui/explorations/prototype.html`.

## Fluid motion and material
The flow should feel like one continuous surface, not a stack of screens.
- **One sheet carries the flow.** Search, route options and drive controls are the same sheet
  changing content and height (`UISheetPresentationController` detents with
  `animateChanges`). No push navigation inside the Map tab. Search lives at the top of the sheet,
  as in Apple Maps, instead of a separate floating card.
- **Springs, interruptible.** Sheet height, banners and cards move on springs
  (`UIView.animate(springDuration:bounce:)`, bounce ≈ 0.15–0.25) and can be grabbed mid-motion.
  Content inside the sheet cross-fades and lifts ~24 pt rather than sliding whole screens.
- **The map reacts.** Compare draws the three routes in (stroke-end animation, ~1 s); selecting a
  card re-colours and raises its polyline. Start Drive zooms and tilts the camera to follow the
  position (`MKMapCamera`), while recenter/style buttons and the privacy pill move off-screen.
- **Drive banners** drop in from the top on a spring; the camera alert scales in, holds, and
  leaves on its own. Ending a drive returns the sheet to idle and shows a brief "Real location
  restored" toast.
- **Material.** Floating controls and the sheet use system blur materials
  (`UIBlurEffect(style: .systemThinMaterial)`, or the current glass material on newer iOS), large
  continuous corner radii, and pill-shaped buttons. Fewer boxed cards: route options are rows
  with a tinted selection instead of bordered cards.
- **Feel.** Press states scale to ~0.96. One light haptic when a drive starts and when it ends;
  none on scrolling or selection.
- **Reduce Motion:** replace springs, zooms and route drawing with short cross-fades; keep
  layout identical. **Reduce Transparency:** solid sheet and control backgrounds.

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
- **Turn-by-turn.** The final Drive screen shows maneuvers ("Right onto W 48th St"). `RouteCandidate`
  has no maneuver steps today, so the providers' step data (OSRM `steps=true`, Valhalla maneuvers,
  GraphHopper instructions) must be parsed. Until then the banner falls back to the next camera.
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
