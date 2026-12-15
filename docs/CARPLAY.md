# CarPlay, directions and app icons

## Turn-by-turn directions (works on any build)

* Plan a Drive or Walk route as usual, then tap **Navigate with real GPS**. Nothing is
  simulated and no device connection is made: the arrow follows the phone's own GPS.
* Maneuvers come from the routing provider (OSRM by default, also Valhalla and GraphHopper).
  `NavigationGuide` (GhostedCore/Navigation.swift) follows the position along the route, shows the
  next turn and distance, speaks prompts at about 800 m, 250 m and 40 m, and reroutes after three
  fixes in a row more than 45 m off the line. A provider that returns no steps gets the camera
  banner instead; the app never invents turns.
* While spoofing, the Drive screen uses the same guide on the simulated position.
* Spoken prompts follow the existing "Spoken alerts" setting.

## CarPlay

`Sources/Ghosted/CarPlay.swift` is a CarPlay navigation scene (`CPMapTemplate`): saved places,
search, route preview with the Fastest/Balanced/Private options, turn-by-turn maneuvers, estimates
and rerouting.

**It only appears on a build signed with the `com.apple.developer.carplay-maps` entitlement.**
That is a restricted entitlement: Apple has to approve the developer account for it
(request at <https://developer.apple.com/carplay/>; see "Requesting CarPlay entitlements" in
Apple's CarPlay documentation), and it goes on a paid-program App ID. A free Apple ID, which is
what Sideloadly and AltStore use, cannot obtain it, and signing with the entitlement anyway makes
the install fail. So with free signing the CarPlay scene is declared but never connects, and
nothing about the phone app changes.

What each setup gets:

| Setup | Phone navigation | CarPlay |
|---|---|---|
| Free Apple ID + Sideloadly | yes | no |
| Paid account, no CarPlay approval | yes | no |
| Paid account with approved CarPlay (Maps) entitlement | yes | yes |
| Mac + Xcode CarPlay Simulator | yes | yes, simulator only |

To enable it with an approved account: set `CODE_SIGN_ENTITLEMENTS` to
`Config/Ghosted-CarPlay.entitlements` in the Xcode project and sign with a profile that carries the
capability. The default `Config/Ghosted.entitlements` is deliberately left without it.

The CarPlay code has been type-checked against stubs only. It has never run in a car or the
CarPlay Simulator.

## Alternate app icons

Settings → Appearance → App icon offers the default plus seven original icons in a generic maps
style: **Atlas** (folded paper map with a pin), **Grid** (street grid with a pin), **Route**
(winding route), **Prism** (colour-sweep pin), **Roads** (pastel blocks with a blue arrow badge),
**Folded** (three-panel map with a red pin) and **Sky** (white pin on cyan). They are not the Google
Maps, Apple Maps or Waze logos and are not copied from them; those are the companies' trademarks.
They are inspired by the general look of map apps only: no "G", no highway shield, no mascot face.

* iOS keeps the name "Ghosted" under the icon and shows a notice when the icon changes. Neither can
  be changed by an app.
* The icons are loose PNGs in `Ghosted/AlternateIcons/`, declared in `Ghosted/Info.plist`
  (`CFBundleAlternateIcons`) and built into the Xcode project. The xtool build does not bundle them,
  so the picker reports that icons can't be changed there.
* Regenerate or restyle them with `python3 Tools/make-alternate-icons.py` (needs Pillow).
