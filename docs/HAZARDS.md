# Cameras, tolls and avoidance

**What is imported.** Ghosted downloads four kinds of point from OpenStreetMap (Overpass API):
ALPR cameras (`surveillance:type=ALPR`, the DeFlock tagging), speed cameras
(`highway=speed_camera`, `enforcement=maxspeed`), red-light cameras
(`enforcement=traffic_signals`) and toll points (`barrier=toll_booth`, `highway=toll_gantry`).

**When.** Automatically, no file needed (Settings > Camera data > Download automatically):
the 3×3 tiles around the first real fix, and the tiles along a trip just before it is planned
(waits at most 12 s, then plans with what it has). A tile is 0.25° square, cached in Caches as
JSON, refreshed after 7 days, and retried 5 minutes after a failure. A hand-imported GeoJSON and
your own reports are kept and merged in; downloaded points within 8 m of a same-kind point are
dropped.

**Timing.** A toll point on the route adds 30 s, a speed camera 4 s, a red-light camera 3 s, an
ALPR nothing (`HazardKind.delaySeconds`). Counted within 25 m of the route line, after live
traffic, so the ETA, the simulated drive and the route bubble all include it.

**Avoidance (Settings > Avoid on routes).** ALPR, speed and red-light cameras are kept out of a
circle of the chosen buffer (default 150 m) by the existing detour search. Toll roads and
highways go to the routing engine: OSRM `exclude=toll,motorway` (retried without it if the server
answers 400), Valhalla `use_tolls`/`use_highways` = 0, GraphHopper a `custom_model` that
downweights them. Tolls and cameras not avoided still count toward the time.

**Globe.** Every map look uses realistic elevation, which is what lets MapKit draw the 3D globe
when zoomed all the way out. The map style menu also has "Show the globe". Not yet seen on a device.
