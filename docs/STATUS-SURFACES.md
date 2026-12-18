# Widget and Live Activity

Ghosted shows whether it is running, and how steady the connection is, in three places:

- **Home Screen widget** (small, medium) and **Lock Screen widgets** (circular, rectangular, inline).
- **Live Activity** on the Lock Screen and in the Dynamic Island, started when a session begins and
  ended when it stops.

## What it says

| Run state | Meaning |
|---|---|
| Off | Nothing simulated; real location. |
| Connecting | Bringing up tunnel, pairing, disk image, location channel. |
| Ready | Connected, but no fake location is being sent. Your phone still reports its real position. |
| Running | Connected and a simulated location is being sent. Shows uptime. |
| Reconnecting | The connection dropped and Ghosted is repairing it (`LocalSpoofingManager.State.recovering`). |
| Blocked | Needs the person; the reason is shown. |
| Not updating | The app has not reported for 2 minutes (iOS froze it). Shown instead of a stale "Running". |

Stability is counted from connection drops in the last 10 minutes (`StabilityTracker`):
0 drops is **Steady**, 1 to 2 is **Shaky**, 3 or more (or blocked) is **Unstable**.

## How it is wired

- `GhostedStatus` / `StabilityTracker` / `GhostedStatusStore` (GhostedCore, tested): the value and the rules.
- `StatusPublisher` (app): follows `SpoofingSession.phase` plus the manager's repair state, re-sends
  every 30 s while a session is live, updates the Live Activity and reloads the widget on changes.
- `GhostedWidgets/` (extension target `GhostedWidgets`, embedded in the app): the widget and the Live Activity UI.

## Sideloading with a free Apple ID

- The **Live Activity** needs only `NSSupportsLiveActivities` (added to Info.plist). No entitlement.
- The **widget** runs in a separate process, so it needs shared storage. The proper route is an App
  Group, which a free account cannot have, so `GhostedStatusStore` also tries a keychain group shared
  by team id (`TEAMID.ghosted.shared`), which free profiles normally allow. **Not verified on a phone.**
  If neither works the widget says "No data" and asks to open Ghosted.
- The extension is one more app id for the free-account limits (10 app ids per week). Sideloadly signs
  the `.appex` along with the app.
- The Xcode project builds the extension. The xtool/SwiftPM build does not include it.
