# Ghosted — iPhone UI design (final)

Status: **built in UIKit** (Map and Setup tabs, Drive mode, camera inspector). Type-checked against
stubs and compiled by the macOS IPA job; **not yet run on a simulator or device.** Code:
`Sources/Ghosted/{MapViewController,SheetViews,MapSupport,DriveViewController,CameraInspectorViewController,SetupViewController,Theme,AppModel}.swift`,
comparison logic in `Sources/GhostedCore/RouteComparison.swift`.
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
Updated after reviewing a screen recording of Vanish (2026-12-14): **no tab bar.** The map is the
whole app. A floating top bar holds the Settings gear and search; a vertical tool rail on the
right holds Recenter, Directions, Satellite, Camera pins and Buffers. All map work happens in one
bottom sheet with detents. Settings opens as a sheet (iOS Settings style: coloured icon tiles,
status badges, a tinted "this iPhone" row that opens a connect guide with Check connection).
Drive is a full-screen cover. The route card has a Speed picker (Real time, 2×, 5×, 10×) before
Start, like Vanish's pace chips.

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

### Motion polish (2026-12-17)
- **Sheet:** release velocity carries into the spring, ends resist like a rubber band, and a light
  tick marks each snap to a new height (`Haptics.tick`).
- **Rail and pill:** step aside with the sheet (slide + fade) and stop taking touches while hidden;
  toggling a tool cross-dissolves instead of rebuilding abruptly.
- **Drive:** banner drops in and the bottom bar rises on entry; a new maneuver cross-dissolves, the
  camera count and pause/play icon cross-dissolve; the camera alert has a warning haptic, arrival a
  success haptic.
- **Toasts:** one at a time (a new one replaces the old); warnings use the amber camera colour.
- **Onboarding:** steps slide in from their side with an animated progress bar.
- **Joystick:** rises in and leaves with a fade.
- **Camera inspector:** sections rise in with a stagger; the on-route status is a tinted card (amber on route, green when avoided); Copy gives a tap.
- **Saved:** list changes dissolve instead of snapping.
- **Settings:** opens at half height and pulls up to full (Privacy opens full); status badges dissolve on refresh; switches, steppers, copy and re-download give a tick or tap.
- Haptics are centralised in `Haptics` (Theme.swift); text swaps use `Theme.setText` and
  `Theme.crossfade`, which skip animation under Reduce Motion.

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

## App-layer status
Done:
- **Route options.** `RoutePlanner.compare` returns Fastest / Balanced / Private, scored by
  `RouteComparison` (GhostedCore, tested). Options that are the same route say so.
- **Progress and failures.** `RouteStreamer` reports every accepted update and why a run ended
  (arrival, or the stream failing); Drive shows both.
- **Map.** `MKMapView` with muted standard style, camera pins (clustered, visible region only),
  route lines with time bubbles, buffer circles.
- **Alert distance and voice.** `alertRadiusMeters` and `speakAlerts` reach `ProximityAlertManager`.
- **Start gating.** `SpoofingSession.canDrive`.
- **Camera import.** Setup imports a GeoJSON file and rebuilds the planner and alerts.
- **Drive cars.** A shaded top-down car lies flat on the tilted Drive map (`CarMarker.swift`):
  red for the simulated position, blue for the real one. During a simulated drive the last real
  fix shows as a dimmed blue car, with a small legend; real-GPS navigation shows only the blue car.
- **Map styles and places.** The rail's map button opens one menu: Muted, Standard, Dark,
  Satellite, Hybrid, and which places to pin (all, food and drink, fuel and charging, parking,
  shopping, parks and outdoors, transit, none). Tapping a place offers the dropped-pin actions.
- **Search as you type.** From and To suggest Apple's completions plus saved pins matched with
  spelling tolerance (`PlaceMatcher`, GhostedCore, tested); typed names resolve to saved pins
  the same way before Apple search.

Still open:
- **Turn-by-turn.** Provider steps are parsed (`RouteStep`) and spoken by `NavigationVoice`; the
  Drive banner falls back to the next camera when a provider returns no steps.
- **Route drawing animation.** MapKit's polyline renderer has no stroke-end animation; routes fade in.
- **Buffer trade-off.** The route card shows each option's extra time versus Fastest (`+N min`),
  but the buffer setting itself does not preview its cost before you change it.
- **Report camera.** Built as a local report: touch and hold the map, choose "Report a camera here…". It is stored on the phone (`reported-cameras.json`), merged into avoidance and alerts, and can be removed from the camera inspector. Nothing is uploaded, so there is still no DeFlock account flow.

## Not verified
Nothing has been run on a simulator or device: layout at 375/440 pt, light/dark, the largest text
size, VoiceOver and the device-session flow all still need a check.

## Modals (Modal.swift)
Every alert, action sheet and prompt is one card, not a system `UIAlertController`: a page sheet
only as tall as its content (custom detent), grabber, 24 pt corners, a 44 pt icon tile, a 13 pt
semibold title and a footnote of context. Three shapes share it.
- **Confirm:** stacked capsule buttons (primary blue, destructive red, plain Cancel). End Drive
  uses a red tile.
- **Prompt:** one rounded field, keyboard up on appear, Return saves. Save pin, Save path,
  App name.
- **Menu:** a grouped list of rows with 28 pt icon tiles (mode symbols, red Delete), scrolling past
  85% of the screen. Pin, place, path and GPX menus.
- Actions run after the card has dismissed. Swiping it down counts as Cancel. Errors are the same
  card with an amber tile and one OK.

App name and icon: see `docs/APP-NAME.md`.
