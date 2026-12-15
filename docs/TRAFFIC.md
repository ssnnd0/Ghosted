# Traffic and realistic simulated drives

Two separate things, with different limits.

## Simulated drives that move like a car (`GhostedCore/Traffic.swift`)

OSRM is now asked for `annotations=distance,speed`, which gives the usual speed of every road
segment. `MovementProfile.driving(...)` turns those into speed zones (about 150 m each), so a
simulated drive crawls through a residential street and speeds up on a motorway instead of
holding 30 mph. The zones are scaled so the drive takes about as long as the route's duration,
including the stops the simulator adds. Heavier traffic means more stops, longer waits and a
bumpier speed. Turn slowdowns, stop-sign style stops and the destination stop were already there.

Applies to Drive mode started from a planned route (`SpoofingSession.drive(option:)`). Walking,
cycling and flying keep their own profiles. Valhalla and GraphHopper give no per-road speeds
here, so they get the route's average speed plus the traffic behaviour.

## Live traffic (`Sources/Ghosted/TrafficEstimator.swift`)

Apple Maps is asked (`MKDirections.calculateETA`) how long the trip takes leaving now, and how
long leaving at the next 3 a.m. The ratio is the congestion factor. It stretches every option's
time and the simulated drive's speed, and the option card says "heavy traffic" and so on.

Limits, stated plainly:

- It is one factor for the whole trip between the two points. It does not know which road is
  jammed, and OSRM still ranks the Fastest, Balanced and Private options by free-flow time, so
  Ghosted does not reroute around a jam.
- The "free flow" half relies on MapKit honouring `departureDate`. If it ignored it, the ratio
  would read as clear; it never shows a delay it did not measure.
- Any failure (offline, MapKit rate limit of about 50 requests a minute, no route) gives
  "Traffic unavailable" and the normal pace.
- Not yet run on a device.

## Settings

Settings > Driving has **Show traffic** (MapKit's coloured roads on every map, off by default) and
**Live traffic times** (the ETA lookup, on by default).
