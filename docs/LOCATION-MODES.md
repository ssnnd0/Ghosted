# Location modes, pins and favourite paths

Four ways to move, one map. Pick one in the planning sheet, or touch and hold the map (or tap a pin) and choose "Teleport here", "Walk here", "Fly here" or "Drive here".

| Mode | What it does | Needs network |
| --- | --- | --- |
| Teleport | Jumps to a point and holds it, re-sending every 5 s with about a metre of drift. | No |
| Walk | Follows the road route at 1.4 m/s. Footpaths are used when the default routing server is in place (OpenStreetMap's foot server); with a custom routing server, or if the foot server is unreachable, it follows car roads and says so. | Yes |
| Fly | A great-circle straight line at 100 m/s (360 km/h), ignoring roads. Speed picker offers 1×, 5×, 10×, 25×. | No |
| Drive | The existing route comparison with camera avoidance. | Yes |

After a drive arrives, the position keeps being held at the destination until you tap **Restore real location**. Tapping End on the drive screen restores the real location straight away.

## Real and simulated position together

- The blue dot is the phone's real GPS, asked for at full accuracy. If Precise Location is off, the app asks once per launch for temporary full accuracy (`NSLocationTemporaryUsageDescriptionDictionary`, key `PreciseLocation`).
- The purple marker is the simulated position.
- **iOS gives the simulated position to every app while a simulation runs, this one included.** So the real fix can only be the last one taken before the simulation began. It stays on the map as a faded ring, labelled with its age and its distance from the simulated position, and is never drawn as live. After a simulation ends, real fixes are ignored for 5 s because the first updates can still carry the simulated position.

## Pins

Touch and hold the map and choose **Save pin…**, **Save as Home** or **Save as Work**. Pins show on the map with an icon per kind (pin, home, work, favourite, food, outdoors). Tap one for the same four moves; change its icon or delete it from the **Saved** list (bookmark button on the tool rail).

## Favourite paths

Plan any route (walk, fly or drive), tap the bookmark in the sheet header and name it. Saved paths live in Documents, one JSON file each, with the mode they were saved in. Replay one at any pace from the Saved list; it starts at the path's first point. A GPX track, route or waypoint file can be imported from the same list.

## Joystick

The game-controller button on the tool rail opens a thumb pad at the bottom of the map. Drag to steer: direction sets the heading, distance from the centre sets the speed, up to the mode's top speed (Walk 1.4, Run 3, Cycle 5.5, Drive 13.4 m/s). The stick sends one position a second, the map follows it, and lifting your thumb stops without clearing the position. **Done** parks the phone where it stopped. Starting a drive, teleport or restore while the joystick is open takes over from it.

## Scheduled trips

Touch and hold the map (or tap a pin, or open one from Saved) and choose **Schedule a trip…**. Pick how to move and a start time. iOS can't launch Ghosted on a timer, so you get a local notification at that time, and the trip starts as soon as the app is open. A trip is still started up to 15 minutes late; after that it is dropped and the app says it was missed. Up to 20 trips are kept, listed under **Scheduled trips** in Saved, where each can be cancelled. A due trip waits while the joystick is in use.

## Not built yet

Walking routes with camera avoidance (walking currently plans one direct footpath route).
