// Route planning for the app layer: turns user input into a camera-aware route. iOS-only.
//
// Like the other files here this sits inside the SwiftPM `Ghosted` target's path and must also
// compile on macOS, hence the guard. The Xcode app target compiles it for real.

#if os(iOS)
import Foundation
import GhostedCore

/// Plans a route from a chosen provider and, when a camera index is available, routes around
/// the geofences it contains.
///
/// This is the piece that makes `AvoidanceRouter` reachable from the UI. It owns no state of
/// its own beyond its dependencies, so it is safe to hold as a `let`.
struct RoutePlanner: Sendable {
    /// The routing backend. Any of the `GhostedCore` providers works; only ones implementing
    /// `routes(from:to:via:alternatives:excluding:)` honour the camera exclusion polygons
    /// natively — the others fall back to `AvoidanceRouter`'s waypoint detours.
    let provider: any RouteProvider

    /// Camera index. Empty means "plan the route, skip avoidance entirely" rather than
    /// failing: a missing GeoJSON export should degrade the feature, not block it.
    let cameras: CameraQuadtree

    /// Every known camera and toll point, whether avoided or not. Only used for timing: a toll
    /// booth or speed camera on the route adds its delay to the estimate.
    var hazards: CameraQuadtree

    /// Every camera kind, avoided or not: what the "N cam" counts and exposure warnings read.
    /// Avoidance settings decide which cameras the route detours around, not which exist.
    var exposure: CameraQuadtree

    var config: AvoidanceConfig

    /// A server that plans for people on foot (footpaths, crossings, stairs-free shortcuts).
    /// Nil when the routing server is a custom one the user pointed the app at, which may only
    /// know car roads; walking then falls back to the road route.
    var footProvider: (any RouteProvider)?

    /// Live congestion for a trip. Defaults to Apple's ETA; tests and other platforms may pass nil.
    var traffic: (@Sendable (Coordinate, Coordinate) async -> TrafficCondition)? = { origin, destination in
        await TrafficEstimator.condition(from: origin, to: destination)
    }

    init(provider: any RouteProvider,
         cameras: CameraQuadtree,
         hazards: CameraQuadtree? = nil,
         exposure: CameraQuadtree? = nil,
         config: AvoidanceConfig = .init()) {
        self.provider = provider
        self.cameras = cameras
        self.hazards = hazards ?? cameras
        self.exposure = exposure ?? cameras
        self.config = config
    }

    /// Builds the provider the app ships with by default.
    ///
    /// OSRM is the default because it needs no API key, which matters for a sideloaded build
    /// that cannot carry a provisioning profile or a key. Point `GhostedRoutingBaseURL` and
    /// `GhostedRoutingAPIKey` in Info.plist at your own Valhalla or GraphHopper to change that
    /// without touching code.
    static func makeDefault(cameras: CameraQuadtree, hazards: CameraQuadtree? = nil,
                            exposure: CameraQuadtree? = nil, avoiding: RoadAvoidance = .none) -> RoutePlanner {
        let transport = URLSessionTransport.makeDefault()
        let info = Bundle.main.infoDictionary ?? [:]
        let baseURL = (info["GhostedRoutingBaseURL"] as? String) ?? "https://router.project-osrm.org"
        let key = info["GhostedRoutingAPIKey"] as? String

        let provider: any RouteProvider
        if let key, !key.isEmpty, baseURL.contains("graphhopper") {
            provider = GraphHopperRouteProvider(baseURL: baseURL, apiKey: key, avoiding: avoiding, transport: transport)
        } else if baseURL.contains("valhalla") {
            provider = ValhallaRouteProvider(baseURL: baseURL, apiKey: key, avoiding: avoiding, transport: transport)
        } else {
            provider = OSRMRouteProvider(baseURL: baseURL, avoiding: avoiding, transport: transport)
        }
        var planner = RoutePlanner(provider: provider, cameras: cameras, hazards: hazards, exposure: exposure)
        // The public OSRM demo only knows roads for cars. OpenStreetMap's own foot server answers
        // the same protocol for footpaths; its profile segment is literally "driving".
        if baseURL == "https://router.project-osrm.org" {
            planner.footProvider = OSRMRouteProvider(baseURL: "https://routing.openstreetmap.de/routed-foot",
                                                     profile: "driving", transport: transport)
        }
        return planner
    }

    /// One walking route on footpaths, scored against the camera index. Falls back to the road
    /// route when no foot server is set or it fails, so Walk always plans something; `onFoot`
    /// says which one the caller got.
    func walk(from origin: Coordinate,
              to destination: Coordinate) async throws -> (options: [ScoredRoute], onFoot: Bool) {
        if let footProvider,
           let routes = try? await footProvider.routes(from: origin, to: destination, via: [], alternatives: false),
           !routes.isEmpty {
            let analyzer = exposure.count > 0 ? ExposureAnalyzer(index: exposure, radius: config.radius) : nil
            let options = RouteComparison.options(alternatives: routes.map { $0.applying(hazards: hazards) },
                                                  avoided: nil, analyzer: analyzer,
                                                  anchors: [origin, destination])
            if let first = options.first { return ([first], true) }
        }
        let planned = try await compare(from: origin, to: destination)
        return (Array(planned.prefix(1)), false)
    }

    /// Plans a route and avoids what it can.
    ///
    /// - Returns: the polyline to stream, plus what could not be avoided. `remainingCameras` is
    ///   reported rather than hidden: a route that still passes a camera is a legitimate
    ///   outcome when detours do not help, and the caller needs to warn about it.
    func plan(from origin: Coordinate,
              to destination: Coordinate) async throws -> PlannedRoute {
        let condition = await traffic?(origin, destination) ?? .unknown
        guard cameras.count > 0 else {
            // No index, so nothing to avoid. Still a real routing call — the demo route is not
            // a fallback, it is a separate thing.
            let candidates = try await provider.routes(from: origin, to: destination,
                                                       via: [], alternatives: true)
            guard let best = candidates.map({ $0.applying(traffic: condition).applying(hazards: hazards) })
                .min(by: { $0.durationSeconds < $1.durationSeconds }) else {
                throw RouterError.noRoute
            }
            var note = hazards.count > 0
                ? "No cameras are being avoided."
                : "No camera index loaded — camera avoidance is inactive."
            if let delay = best.hazardTiming.summary { note += " Time includes \(delay)." }
            return PlannedRoute(polyline: best.polyline,
                                distanceMeters: best.distanceMeters,
                                durationSeconds: best.durationSeconds,
                                cameraHits: [],
                                viaWaypoints: [],
                                routeCalls: 1,
                                avoidanceApplied: false,
                                message: note,
                                steps: best.steps,
                                hazards: best.hazardTiming)
        }

        let router = AvoidanceRouter(provider: provider, cameras: cameras, config: config)
        let outcome = try await router.route(from: origin, to: destination)
        let route = outcome.route.applying(traffic: condition).applying(hazards: hazards)
        var note = Self.summarize(outcome)
        if let delay = route.hazardTiming.summary { note += " Time includes \(delay)." }
        return PlannedRoute(
            polyline: outcome.route.polyline,
            distanceMeters: outcome.route.distanceMeters,
            durationSeconds: route.durationSeconds,
            cameraHits: outcome.remainingCameras,
            viaWaypoints: outcome.vias,
            routeCalls: outcome.routeCalls,
            avoidanceApplied: !outcome.vias.isEmpty,
            message: note,
            steps: outcome.route.steps,
            hazards: route.hazardTiming
        )
    }

    /// Plans the three options the comparison sheet shows: Fastest, Balanced and Private.
    ///
    /// One plain provider call for the alternatives, plus the avoidance search when there is a
    /// camera index. An avoidance failure does not fail the comparison: the provider's own
    /// alternatives are still worth showing, and they are scored the same way.
    func compare(from origin: Coordinate,
                 to destination: Coordinate) async throws -> [ScoredRoute] {
        async let congestion = traffic?(origin, destination) ?? .unknown
        let alternatives = try await provider.routes(from: origin, to: destination,
                                                     via: [], alternatives: true)
        let condition = await congestion
        var avoided: (route: RouteCandidate, vias: [Coordinate])?
        if cameras.count > 0 {
            let router = AvoidanceRouter(provider: provider, cameras: cameras, config: config)
            if let outcome = try? await router.route(from: origin, to: destination) {
                avoided = (outcome.route.applying(traffic: condition).applying(hazards: hazards), outcome.vias)
            }
        }
        let analyzer = exposure.count > 0 ? ExposureAnalyzer(index: exposure, radius: config.radius) : nil
        let options = RouteComparison.options(alternatives: alternatives.map { $0.applying(traffic: condition).applying(hazards: hazards) },
                                              avoided: avoided,
                                              analyzer: analyzer, anchors: [origin, destination])
        guard !options.isEmpty else { throw RouterError.noRoute }
        return options
    }

    /// Reads the planned route against the index without calling the router — used to show the
    /// user what a straight route would cost before they commit to streaming it.
    func previewExposure(of polyline: [Coordinate]) -> RouteExposureStatus {
        let path = RoutePath(polyline)
        let analyzer = ExposureAnalyzer(index: exposure, radius: config.radius)
        return RouteExposureStatus.summary(
            totalDistanceMeters: path.length,
            remainingDistanceMeters: path.length,
            cameraHits: analyzer.hits(along: path, ignoringNear: [])
        )
    }

    private static func summarize(_ outcome: AvoidanceOutcome) -> String {
        let total = outcome.routeCalls
        let detours = outcome.vias.count
        var parts = ["Planned in \(total) routing call\(total == 1 ? "" : "s")"]
        if detours > 0 {
            parts.append("routed around camera geofences via \(detours) waypoint\(detours == 1 ? "" : "s")")
        } else {
            parts.append("no detour needed")
        }
        if outcome.remainingCameras.isEmpty {
            parts.append("no cameras remain on the route")
        } else {
            // CameraNode carries only an id, not a human-readable name — the source data has no labels.
            let ids = outcome.remainingCameras.map { String($0.id) }.joined(separator: ", ")
            parts.append("still passes \(outcome.remainingCameras.count) camera\(outcome.remainingCameras.count == 1 ? "" : "s") (#\(ids))")
        }
        return parts.joined(separator: "; ") + "."
    }
}

/// The result of a planning call: what to stream, and an honest account of what could not be avoided.
struct PlannedRoute: Sendable {
    let polyline: [Coordinate]
    let distanceMeters: Double
    let durationSeconds: Double
    /// Cameras the returned polyline still passes within `AvoidanceConfig.radius` of.
    let cameraHits: [CameraNode]
    /// Pass-through waypoints the avoidance algorithm inserted.
    let viaWaypoints: [Coordinate]
    /// How many times the provider was asked for a route — the cost of the avoidance search.
    let routeCalls: Int
    let avoidanceApplied: Bool
    let message: String
    /// Turn-by-turn maneuvers from the routing provider; empty if it gave none.
    var steps: [RouteStep] = []
    /// Toll and camera delays already inside `durationSeconds`.
    var hazards: HazardTiming = .none

    var pointCount: Int { polyline.count }

    /// Human-readable distance and duration for a route preview.
    var summary: String {
        let km = distanceMeters / 1000
        let minutes = Int((durationSeconds / 60).rounded())
        let distanceText = km < 1
            ? "\(Int(distanceMeters.rounded())) m"
            : String(format: "%.1f km", km)
        return "\(distanceText) · ~\(minutes) min · \(pointCount) points"
    }
}

extension PlannedRoute {
    /// A comparison option the user chose to drive.
    init(option: ScoredRoute) {
        self.init(polyline: option.candidate.polyline,
                  distanceMeters: option.distanceMeters,
                  durationSeconds: option.durationSeconds,
                  cameraHits: option.hits.map(\.camera),
                  viaWaypoints: option.vias,
                  routeCalls: 0,
                  avoidanceApplied: !option.vias.isEmpty,
                  message: "\(option.kind.title) route; \(Format.count(option.cameraCount, "camera")) on it.",
                  steps: option.candidate.steps,
                  hazards: option.candidate.hazardTiming)
    }
}
#endif