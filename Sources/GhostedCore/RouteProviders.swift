// Production `RouteProvider` implementations.
//
// GhostedCore stays free of any networking framework — it must build on Linux and Windows, where
// `URLSession` lives in `FoundationNetworking` or nowhere at all. The HTTP layer is therefore
// abstract: a provider builds an `HTTPRequest`, something else performs it. On iOS the performer is
// `URLSessionTransport` in Sources/Spoofing; in tests it is a canned responder. That is what makes
// every provider below fully unit-testable without a network.
//
// Implemented:
//
//   OSRM         GET  /route/v1/{profile}/{lon,lat;lon,lat;…}   polyline6, no key needed
//   Valhalla     POST /route  (JSON body)                       polyline6, native avoid-polygons
//   GraphHopper  POST /api/1/route (JSON body)                  raw GeoJSON points, key optional
//
// All three sit behind `RouteProvider`, so `AvoidanceRouter` never learns which one is in use.

import Foundation

// MARK: - Transport abstraction

public struct HTTPRequest: Sendable {
    public enum Method: String, Sendable { case get = "GET", post = "POST" }

    public var method: Method
    public var url: String
    public var headers: [String: String]
    public var body: Data?

    public init(method: Method, url: String, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    public var isSuccess: Bool { (200..<300).contains(status) }

    /// Best-effort text for an error body, truncated so a large HTML error page does not end up
    /// inside a UI label.
    public var bodyExcerpt: String {
        let text = String(data: body, encoding: .utf8) ?? "<\(body.count) bytes of non-UTF8 data>"
        return text.count > 300 ? String(text.prefix(300)) + "…" : text
    }
}

/// Performs an `HTTPRequest`. Implementations must be safe to call from multiple tasks.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

// MARK: - Shared provider plumbing

enum ProviderSupport {
    /// Appends query items, skipping empty values so a missing API key does not become `?key=`
    /// — which some servers treat as a valid-but-wrong key rather than an absent one.
    static func addingQuery(_ items: [(String, String?)], to base: String) -> String {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))
        var pairs: [String] = []
        for (name, value) in items {
            guard let value, !value.isEmpty else { continue }
            pairs.append("\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)")
        }
        guard !pairs.isEmpty else { return base }
        return base + (base.contains("?") ? "&" : "?") + pairs.joined(separator: "&")
    }

    /// Runs a request and throws `RouterError.http` for any non-2xx. `name` only disambiguates
    /// which provider failed when several share a backend.
    static func perform(_ request: HTTPRequest, via transport: HTTPTransport, named name: String) async throws -> Data {
        let response = try await transport.send(request)
        guard response.isSuccess else {
            throw RouterError.http(response.status, "\(name) returned HTTP \(response.status): \(response.bodyExcerpt)")
        }
        return response.body
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, named name: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw RouterError.providerFailure(
                "\(name) returned JSON that does not match the expected shape: \(error)")
        }
    }

    static func encode<T: Encodable>(_ value: T, named name: String) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw RouterError.providerFailure("\(name) request body could not be encoded: \(error)")
        }
    }

    /// `Double` rounded to 6 decimals (~11 cm). Trims float noise out of request bodies and
    /// request URLs without losing any precision a router could use.
    static func rounded(_ v: Double) -> Double {
        (v * 1_000_000).rounded() / 1_000_000
    }

    /// `"lon,lat"` — the order OSRM uses in path segments and the GeoJSON order.
    static func lonLat(_ c: Coordinate) -> String {
        "\(rounded(c.longitude)),\(rounded(c.latitude))"
    }
}

// MARK: - OSRM

/// OpenStreetRM Routing Machine. Needs no API key, which is why it is the default for a
/// sideloaded build.
///
/// The public demo host (`router.project-osrm.org`) is rate-limited and explicitly not for
/// production traffic — self-host, or point this at your own instance.
public struct OSRMRouteProvider: RouteProvider {
    public var baseURL: String
    /// Must exist on the server: `"car"`, `"bike"`, `"foot"`.
    public var profile: String
    public var transport: HTTPTransport
    /// Road classes to keep off. Sent as OSRM's `exclude`, which only works when the server's
    /// profile defines those classes; a server that refuses it is retried without it.
    public var avoiding: RoadAvoidance

    public init(baseURL: String = "https://router.project-osrm.org",
                profile: String = "car",
                avoiding: RoadAvoidance = .none,
                transport: HTTPTransport) {
        self.baseURL = baseURL
        self.profile = profile
        self.avoiding = avoiding
        self.transport = transport
    }

    /// `exclude=toll,motorway` for the classes being avoided; nil when none.
    var excludeClasses: String? {
        let classes = (avoiding.tolls ? ["toll"] : []) + (avoiding.highways ? ["motorway"] : [])
        return classes.isEmpty ? nil : classes.joined(separator: ",")
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool) async throws -> [RouteCandidate] {
        try await routes(from: origin, to: destination, via: via, alternatives: alternatives, excluding: [])
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool,
                       excluding: [GeoRect]) async throws -> [RouteCandidate] {
        // OSRM has no exclude-polygons parameter, so `excluding` is ignored. That is the
        // documented fallback, not an oversight: `AvoidanceRouter` still detours via waypoints.
        let stops = [origin] + via + [destination]
        let path = stops.map(ProviderSupport.lonLat).joined(separator: ";")
        func url(excluding classes: String?) -> String {
            ProviderSupport.addingQuery(
                [("overview", "full"), ("geometries", "polyline6"),
                 ("alternatives", alternatives ? "true" : nil), ("steps", "true"),
                 ("annotations", "distance,speed"), ("exclude", classes)],
                to: "\(baseURL)/route/v1/\(profile)/\(path)")
        }

        let data: Data
        do {
            data = try await ProviderSupport.perform(
                HTTPRequest(method: .get, url: url(excluding: excludeClasses)), via: transport, named: "OSRM")
        } catch RouterError.http(let status, _) where excludeClasses != nil && status == 400 {
            // The server has no such road class (the public demo's profile may not). A route
            // that ignores the preference beats no route.
            data = try await ProviderSupport.perform(
                HTTPRequest(method: .get, url: url(excluding: nil)), via: transport, named: "OSRM")
        }

        struct Route: Decodable {
            struct Step: Decodable {
                struct Maneuver: Decodable {
                    let location: [Double]
                    let type: String
                    let modifier: String?
                    let exit: Int?
                }
                let name: String?
                let maneuver: Maneuver
            }
            struct Annotation: Decodable {
                let distance: [Double]?
                let speed: [Double]?
            }
            struct Leg: Decodable { let steps: [Step]?; let annotation: Annotation? }
            let distance: Double
            let duration: Double
            let geometry: String
            let legs: [Leg]?
        }
        struct Response: Decodable {
            let code: String
            let routes: [Route]?
            let message: String?
        }

        let decoded = try ProviderSupport.decode(Response.self, from: data, named: "OSRM")
        guard decoded.code == "Ok" else {
            throw RouterError.providerFailure("OSRM: \(decoded.message ?? decoded.code)")
        }
        guard let routes = decoded.routes, !routes.isEmpty else { throw RouterError.noRoute }

        return routes.map { route in
            // Each leg ends in "arrive" and the next begins with "depart". Only the route's own
            // first depart and last arrive are real; the others are via points, which are
            // pass-through, so a driver must not be told they have arrived.
            var steps: [RouteStep] = []
            let legs = route.legs ?? []
            for (legIndex, leg) in legs.enumerated() {
                for step in leg.steps ?? [] {
                    if step.maneuver.type == "arrive", legIndex < legs.count - 1 { continue }
                    if step.maneuver.type == "depart", legIndex > 0 { continue }
                    guard step.maneuver.location.count >= 2,
                          let mapped = StepMapping.osrm(
                            type: step.maneuver.type, modifier: step.maneuver.modifier,
                            exit: step.maneuver.exit, name: step.name ?? "",
                            location: Coordinate(latitude: step.maneuver.location[1],
                                                 longitude: step.maneuver.location[0]))
                    else { continue }
                    steps.append(mapped)
                }
            }
            // Per-edge distance and speed, in route order across all legs. A leg whose two
            // arrays disagree in length is skipped rather than mis-paired.
            var samples: [SpeedSample] = []
            for leg in legs {
                guard let d = leg.annotation?.distance, let v = leg.annotation?.speed, d.count == v.count
                else { continue }
                for (dist, speed) in zip(d, v) where dist > 0 && speed.isFinite {
                    samples.append(SpeedSample(distance: dist, speed: speed))
                }
            }
            return RouteCandidate(polyline: Geo.decodePolyline(route.geometry, precision: .p1e6),
                                  distanceMeters: route.distance,
                                  durationSeconds: route.duration,
                                  steps: steps, speedSamples: samples)
        }
    }
}

// MARK: - Valhalla

/// Valhalla — the FOSS router behind Mapbox Directions.
///
/// The only provider here with **native avoid-polygons**, so it can satisfy the hard-exclusion
/// case in ARCHITECTURE.md instead of approximating it with waypoint detours. Self-hosted; there
/// is no public shared instance.
public struct ValhallaRouteProvider: RouteProvider {
    public var baseURL: String
    /// `"auto"`, `"bicycle"`, `"pedestrian"`, `"truck"`, …
    public var costing: String
    /// Only for a hosted Valhalla (e.g. Mapbox). Self-hosted Valhalla needs none.
    public var apiKey: String?
    public var transport: HTTPTransport
    /// Tolls and highways are discouraged through `costing_options` (`use_tolls`/`use_highways`).
    public var avoiding: RoadAvoidance

    public init(baseURL: String,
                costing: String = "auto",
                apiKey: String? = nil,
                avoiding: RoadAvoidance = .none,
                transport: HTTPTransport) {
        self.baseURL = baseURL
        self.costing = costing
        self.apiKey = apiKey
        self.avoiding = avoiding
        self.transport = transport
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool) async throws -> [RouteCandidate] {
        try await routes(from: origin, to: destination, via: via, alternatives: alternatives, excluding: [])
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool,
                       excluding: [GeoRect]) async throws -> [RouteCandidate] {
        struct Location: Encodable {
            let lat: Double
            let lon: Double
            var type: String?
            var shape: [Location]?

            init(lat: Double, lon: Double) {
                self.lat = ProviderSupport.rounded(lat)
                self.lon = ProviderSupport.rounded(lon)
            }
            init(_ c: Coordinate) { self.init(lat: c.latitude, lon: c.longitude) }
            init(exclude rect: GeoRect) {
                let c = rect.center
                self.init(lat: c.latitude, lon: c.longitude)
                self.type = "exclude"
                self.shape = rect.cornersCounterClockwise.map { Location(lat: $0.latitude, lon: $0.longitude) }
            }
        }
        struct DirectionsOptions: Encodable {
            let units: String
            let language: String
        }
        struct CostingOptions: Encodable {
            let use_tolls: Double?
            let use_highways: Double?
        }
        struct Body: Encodable {
            let locations: [Location]
            let costing: String
            let costing_options: [String: CostingOptions]?
            let directions_options: DirectionsOptions
            let alternates: Int?
        }

        // Locations are [lat, lon] objects. An exclude polygon is just another location carrying
        // a `shape` ring; Valhalla accepts them interleaved with the stops.
        var locations = [Location(origin)]
        locations += via.map(Location.init)
        locations.append(Location(destination))
        locations += excluding.map(Location.init(exclude:))

        // 0 = avoid as far as possible; leaving a field out keeps Valhalla's default.
        let options = avoiding.isNone ? nil : [costing: CostingOptions(
            use_tolls: avoiding.tolls ? 0 : nil, use_highways: avoiding.highways ? 0 : nil)]
        let body = Body(locations: locations,
                        costing: costing,
                        costing_options: options,
                        directions_options: DirectionsOptions(units: "kilometers", language: "en-GB"),
                        alternates: alternatives ? 2 : nil)

        var headers = ["Content-Type": "application/json"]
        if let apiKey, !apiKey.isEmpty { headers["api_key"] = apiKey }

        let data = try await ProviderSupport.perform(
            HTTPRequest(method: .post, url: "\(baseURL)/route",
                        headers: headers,
                        body: try ProviderSupport.encode(body, named: "Valhalla")),
            via: transport, named: "Valhalla")

        // Real Valhalla sends `"status": 0` (a number) beside `status_message`; the object form
        // `{"code":…, "status_message":…}` is accepted too.
        struct Status: Decodable {
            let code: Int?
            let status_message: String?
            enum Keys: String, CodingKey { case code, status_message }
            init(from decoder: Decoder) throws {
                if let single = try? decoder.singleValueContainer(), let n = try? single.decode(Int.self) {
                    code = n
                    status_message = nil
                    return
                }
                let c = try decoder.container(keyedBy: Keys.self)
                code = try c.decodeIfPresent(Int.self, forKey: .code)
                status_message = try c.decodeIfPresent(String.self, forKey: .status_message)
            }
        }
        struct Trip: Decodable {
            struct Summary: Decodable { let length: Double; let time: Double }
            struct Maneuver: Decodable {
                let type: Int
                let street_names: [String]?
                let begin_shape_index: Int
                let roundabout_exit_count: Int?
            }
            struct Leg: Decodable { let shape: String; let maneuvers: [Maneuver]? }
            let summary: Summary
            let legs: [Leg]
            let status: Status?
            let status_message: String?
        }
        struct Response: Decodable {
            let trip: Trip?
            let error: String?
        }

        let decoded = try ProviderSupport.decode(Response.self, from: data, named: "Valhalla")
        if let error = decoded.error { throw RouterError.providerFailure("Valhalla: \(error)") }
        guard let trip = decoded.trip else { throw RouterError.noRoute }
        if let code = trip.status?.code, code != 0 {
            throw RouterError.providerFailure(
                "Valhalla: \(trip.status?.status_message ?? trip.status_message ?? "code \(code)")")
        }
        guard !trip.legs.isEmpty else { throw RouterError.noRoute }

        // Each leg's shape is delta-encoded *from zero*, not from the previous leg's last point.
        // Concatenating the encoded strings before decoding would splice two unrelated delta
        // streams together and produce a route in the wrong place, so decode leg by leg.
        // Consecutive legs repeat their shared endpoint exactly; drop those duplicates so the
        // simulator does not stutter at each via point.
        var polyline: [Coordinate] = []
        var steps: [RouteStep] = []
        for (legIndex, leg) in trip.legs.enumerated() {
            let legPoints = Geo.decodePolyline(leg.shape, precision: .p1e6)
            for maneuver in leg.maneuvers ?? [] {
                // Each leg starts with its own "start" and ends with "destination"; on via legs
                // those are pass-through points, not a departure or an arrival.
                if maneuver.type == 4 || maneuver.type == 5 || maneuver.type == 6, legIndex < trip.legs.count - 1 { continue }
                if (1...3).contains(maneuver.type), legIndex > 0 { continue }
                guard legPoints.indices.contains(maneuver.begin_shape_index),
                      let step = StepMapping.valhalla(type: maneuver.type,
                                                      name: maneuver.street_names?.first ?? "",
                                                      exit: maneuver.roundabout_exit_count,
                                                      location: legPoints[maneuver.begin_shape_index])
                else { continue }
                steps.append(step)
            }
            for point in legPoints where polyline.last != point {
                polyline.append(point)
            }
        }
        guard polyline.count > 1 else { throw RouterError.noRoute }

        return [RouteCandidate(polyline: polyline,
                               distanceMeters: trip.summary.length * 1000,   // units=km
                               durationSeconds: trip.summary.time,            // already seconds
                               steps: steps)]
    }
}

// MARK: - GraphHopper

/// GraphHopper Directions API. The hosted free tier needs a key; self-hosted can omit it.
public struct GraphHopperRouteProvider: RouteProvider {
    public var baseURL: String
    public var apiKey: String?
    /// `"car"`, `"bike"`, `"foot"`, …
    public var vehicle: String
    public var transport: HTTPTransport
    /// Sent as a `custom_model` that makes those roads 10× less attractive rather than banning
    /// them, so a trip with no other way still gets a route.
    public var avoiding: RoadAvoidance

    public init(baseURL: String = "https://api.graphhopper.com",
                apiKey: String? = nil,
                vehicle: String = "car",
                avoiding: RoadAvoidance = .none,
                transport: HTTPTransport) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.vehicle = vehicle
        self.avoiding = avoiding
        self.transport = transport
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool) async throws -> [RouteCandidate] {
        try await routes(from: origin, to: destination, via: via, alternatives: alternatives, excluding: [])
    }

    public func routes(from origin: Coordinate,
                       to destination: Coordinate,
                       via: [Coordinate],
                       alternatives: Bool,
                       excluding: [GeoRect]) async throws -> [RouteCandidate] {
        // GraphHopper has no polygon exclusion. `ch.disable=true` plus a flexible POST is what
        // makes intermediate waypoints work on a non-matrix profile.
        struct Body: Encodable {
            // GraphHopper's `points` order is [lat, lon] — the opposite of its own GeoJSON output.
            let points: [[Double]]
            struct Rule: Encodable { let `if`: String; let multiply_by: String }
            struct Model: Encodable { let priority: [Rule] }
            let custom_model: Model?
        }

        let stops = [origin] + via + [destination]
        var rules: [Body.Rule] = []
        if avoiding.tolls { rules.append(.init(if: "toll != NO", multiply_by: "0.1")) }
        if avoiding.highways { rules.append(.init(if: "road_class == MOTORWAY", multiply_by: "0.1")) }
        let body = Body(points: stops.map { [ProviderSupport.rounded($0.latitude), ProviderSupport.rounded($0.longitude)] },
                        custom_model: rules.isEmpty ? nil : .init(priority: rules))

        // `alternative_route` is only honoured with no intermediate waypoints; GraphHopper
        // rejects the combination, so asking when `via` is populated is worse than not asking.
        let url = ProviderSupport.addingQuery(
            [("points_encoded", "false"), ("ch.disable", "true"), ("instructions", "true"),
             ("vehicle", vehicle), ("key", apiKey),
             ("algorithm", (alternatives && via.isEmpty && avoiding.isNone) ? "alternative_route" : nil)],
            to: "\(baseURL)/api/1/route")

        let data = try await ProviderSupport.perform(
            HTTPRequest(method: .post, url: url,
                        headers: ["Content-Type": "application/json"],
                        body: try ProviderSupport.encode(body, named: "GraphHopper")),
            via: transport, named: "GraphHopper")

        struct Path: Decodable {
            struct Points: Decodable {
                /// GeoJSON order: [lon, lat].
                let coordinates: [[Double]]
            }
            struct Instruction: Decodable {
                let sign: Int
                let street_name: String?
                let interval: [Int]
                let exit_number: Int?
            }
            let distance: Double
            /// Milliseconds.
            let time: Int
            let points: Points
            let instructions: [Instruction]?
        }
        struct Response: Decodable {
            let paths: [Path]?
            let message: String?
        }

        let decoded = try ProviderSupport.decode(Response.self, from: data, named: "GraphHopper")
        guard let paths = decoded.paths, !paths.isEmpty else {
            throw RouterError.providerFailure("GraphHopper: \(decoded.message ?? "no paths in response")")
        }

        return paths.map { path in
            let polyline = path.points.coordinates.compactMap { pair -> Coordinate? in
                guard pair.count >= 2 else { return nil }
                return Coordinate(latitude: pair[1], longitude: pair[0])
            }
            let steps: [RouteStep] = (path.instructions ?? []).compactMap { ins in
                guard let first = ins.interval.first, path.points.coordinates.indices.contains(first),
                      path.points.coordinates[first].count >= 2 else { return nil }
                let pair = path.points.coordinates[first]
                return StepMapping.graphHopper(sign: ins.sign, name: ins.street_name ?? "",
                                               exit: ins.exit_number,
                                               location: Coordinate(latitude: pair[1], longitude: pair[0]))
            }
            return RouteCandidate(polyline: polyline,
                                  distanceMeters: path.distance,
                                  durationSeconds: Double(path.time) / 1000,
                                  steps: steps)
        }
    }
}

// MARK: - GeoRect polygon support (used by Valhalla's avoid-polygons)

extension GeoRect {
    /// The rectangle's centre. Valhalla anchors an excluded polygon on any vertex of its ring, but
    /// the centre is the least surprising value to report and keeps the request deterministic.
    var center: Coordinate {
        Coordinate(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
    }

    /// The rectangle's corners in counter-clockwise order, with the first corner repeated to close
    /// the ring — Valhalla requires the ring's last vertex to equal its first.
    var cornersCounterClockwise: [Coordinate] {
        [
            Coordinate(latitude: minLat, longitude: minLon),
            Coordinate(latitude: minLat, longitude: maxLon),
            Coordinate(latitude: maxLat, longitude: maxLon),
            Coordinate(latitude: maxLat, longitude: minLon),
            Coordinate(latitude: minLat, longitude: minLon),
        ]
    }
}