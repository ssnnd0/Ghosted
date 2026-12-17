// Things on the road that cost time or privacy: ALPR cameras, speed cameras, red-light
// cameras and toll booths. This file owns what they are, how they are fetched from
// OpenStreetMap (Overpass), how long each one adds to a trip, and which road classes the
// user wants to avoid. Foundation-only, so all of it runs under `swift test`.

import Foundation

public enum HazardKind: String, CaseIterable, Sendable, Codable {
    case alpr, speedCamera, redLightCamera, tollBooth

    public var title: String {
        switch self {
        case .alpr: return "ALPR camera"
        case .speedCamera: return "Speed camera"
        case .redLightCamera: return "Red-light camera"
        case .tollBooth: return "Toll point"
        }
    }

    public var plural: String {
        switch self {
        case .alpr: return "ALPR cameras"
        case .speedCamera: return "speed cameras"
        case .redLightCamera: return "red-light cameras"
        case .tollBooth: return "toll points"
        }
    }

    /// Cameras raise proximity alerts; a toll booth is not something to be warned about.
    public var isCamera: Bool { self != .tollBooth }

    /// Seconds a car typically loses passing one: a toll booth means queueing and paying, a
    /// speed or red-light camera means easing off. ALPRs cost nothing.
    public var delaySeconds: Double {
        switch self {
        case .alpr: return 0
        case .speedCamera: return 4
        case .redLightCamera: return 3
        case .tollBooth: return 30
        }
    }
}

/// Which kinds of road the routing engine should keep off.
public struct RoadAvoidance: Equatable, Sendable, Codable {
    public var tolls: Bool
    public var highways: Bool
    public init(tolls: Bool = false, highways: Bool = false) {
        self.tolls = tolls
        self.highways = highways
    }
    public var isNone: Bool { !tolls && !highways }
    public static let none = RoadAvoidance()
}

// MARK: - Index helpers

extension CameraQuadtree {
    /// A new index holding only the given kinds.
    public func filtered(kinds: Set<HazardKind>) -> CameraQuadtree {
        let out = CameraQuadtree()
        guard !kinds.isEmpty else { return out }
        for node in allCameras() where kinds.contains(node.kind) { out.insert(node) }
        return out
    }

    public func count(of kind: HazardKind) -> Int {
        var n = 0
        query(in: GeoRect(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180)) { if $0.kind == kind { n += 1 } }
        return n
    }

    /// Inserts `node` unless one of the same kind is already within `radius` metres.
    @discardableResult
    public func insertUnlessDuplicate(_ node: CameraNode, radius: Double = 8) -> Bool {
        if query(near: node.coordinate, radius: radius).contains(where: { $0.kind == node.kind }) { return false }
        insert(node)
        return true
    }
}

// MARK: - Time cost on a route

public struct HazardTiming: Equatable, Sendable {
    public var seconds: Double
    public var counts: [HazardKind: Int]

    public static let none = HazardTiming(seconds: 0, counts: [:])

    /// How far from the road line a point still counts as being on it.
    public static let onRouteRadius: Double = 25

    public static func along(_ polyline: [Coordinate], index: CameraQuadtree) -> HazardTiming {
        guard index.count > 0, polyline.count > 1 else { return .none }
        let hits = ExposureAnalyzer(index: index, radius: onRouteRadius)
            .hits(along: RoutePath(polyline), ignoringNear: [])
        var counts: [HazardKind: Int] = [:]
        var seconds = 0.0
        for hit in hits {
            counts[hit.camera.kind, default: 0] += 1
            seconds += hit.camera.kind.delaySeconds
        }
        return HazardTiming(seconds: seconds, counts: counts)
    }

    /// "2 toll points, 1 speed camera" for the kinds that cost time; nil when none do.
    public var summary: String? {
        let parts = HazardKind.allCases.compactMap { kind -> String? in
            guard kind.delaySeconds > 0, let n = counts[kind], n > 0 else { return nil }
            return "\(n) \(n == 1 ? kind.title.lowercased() : kind.plural)"
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

extension RouteCandidate {
    /// This route with toll and camera delays added to its time. Apply after traffic, since a
    /// toll queue is a fixed cost and not something congestion stretches.
    public func applying(hazards index: CameraQuadtree) -> RouteCandidate {
        let timing = HazardTiming.along(polyline, index: index)
        guard timing.seconds > 0 || !timing.counts.isEmpty else { return self }
        var copy = self
        copy.hazardTiming = timing
        copy.durationSeconds += timing.seconds
        return copy
    }
}

// MARK: - OpenStreetMap import

/// Compact stored form of an imported point.
public struct HazardRecord: Codable, Equatable, Sendable {
    public var osmID: Int64
    public var latitude: Double
    public var longitude: Double
    public var kind: HazardKind
    public var direction: Double?

    /// Offset keeps imported ids clear of GeoJSON row numbers (small) and reports (negative).
    public static let idOffset: Int64 = 1 << 40
    public var node: CameraNode {
        CameraNode(id: osmID + Self.idOffset, latitude: latitude, longitude: longitude,
                   direction: direction, kind: kind)
    }
}

/// A 0.25° square of the map, the unit that is downloaded and cached.
public struct HazardTile: Hashable, Sendable {
    public static let size = 0.25
    public let row: Int
    public let col: Int

    public init(row: Int, col: Int) { self.row = row; self.col = col }
    public init(containing c: Coordinate) {
        row = Int((c.latitude / Self.size).rounded(.down))
        col = Int((c.longitude / Self.size).rounded(.down))
    }

    public var id: String { "\(row)_\(col)" }
    public var rect: GeoRect {
        GeoRect(minLat: Double(row) * Self.size, maxLat: Double(row + 1) * Self.size,
                minLon: Double(col) * Self.size, maxLon: Double(col + 1) * Self.size)
    }

    /// Tiles covering the trip from `a` to `b`: the straight line plus a one-tile margin, so a
    /// detour either side is covered. Capped so a cross-country trip stays cheap.
    public static func corridor(from a: Coordinate, to b: Coordinate, limit: Int = 48) -> [HazardTile] {
        let km = Geo.haversine(a, b) / 1000
        let steps = max(1, Int(km / 12))
        var seen = Set<HazardTile>()
        var road: [HazardTile] = []
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let p = Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t,
                               longitude: a.longitude + (b.longitude - a.longitude) * t)
            let tile = HazardTile(containing: p)
            if seen.insert(tile).inserted { road.append(tile) }
        }
        // Every tile on the line comes before any margin tile, so a cap cuts margins, not road.
        var margins: [HazardTile] = []
        for base in road {
            for (dr, dc) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let tile = HazardTile(row: base.row + dr, col: base.col + dc)
                if seen.insert(tile).inserted { margins.append(tile) }
            }
        }
        return Array((road + margins).prefix(limit))
    }
}

public enum HazardOverpass {
    public static let endpoint = "https://overpass-api.de/api/interpreter"

    /// One query for every kind in a tile. DeFlock maps ALPRs as `surveillance:type=ALPR`.
    public static func query(for rect: GeoRect) -> String {
        let box = String(format: "(%.5f,%.5f,%.5f,%.5f)", rect.minLat, rect.minLon, rect.maxLat, rect.maxLon)
        return """
        [out:json][timeout:60];
        (
          node["surveillance:type"="ALPR"]\(box);
          node["highway"="speed_camera"]\(box);
          node["enforcement"="maxspeed"]\(box);
          node["enforcement"="traffic_signals"]\(box);
          node["barrier"="toll_booth"]\(box);
          node["highway"="toll_gantry"]\(box);
        );
        out body;
        """
    }

    public static func request(for rect: GeoRect) -> HTTPRequest {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#;"))
        let encoded = query(for: rect).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return HTTPRequest(method: .post, url: endpoint,
                           headers: ["Content-Type": "application/x-www-form-urlencoded"],
                           body: Data("data=\(encoded)".utf8))
    }

    public static func kind(of tags: [String: String]) -> HazardKind? {
        if tags["surveillance:type"]?.uppercased() == "ALPR" { return .alpr }
        if tags["highway"] == "speed_camera" || tags["enforcement"] == "maxspeed" { return .speedCamera }
        if tags["enforcement"] == "traffic_signals" { return .redLightCamera }
        if tags["barrier"] == "toll_booth" || tags["highway"] == "toll_gantry" { return .tollBooth }
        return nil
    }

    public static func parse(_ data: Data) throws -> [HazardRecord] {
        struct Reply: Decodable {
            struct Element: Decodable {
                let type: String
                let id: Int64
                let lat: Double?
                let lon: Double?
                let tags: [String: String]?
            }
            let elements: [Element]
            /// Overpass answers HTTP 200 with a `remark` when a query dies mid-run (timeout, out
            /// of memory), sometimes with half the elements. That is a failure, not an empty tile.
            let remark: String?
        }
        let reply: Reply
        do { reply = try JSONDecoder().decode(Reply.self, from: data) }
        catch { throw RouterError.providerFailure("Overpass returned something that is not map data: \(error)") }
        if let remark = reply.remark {
            throw RouterError.providerFailure("Overpass stopped the query: \(remark)")
        }
        return reply.elements.compactMap { e in
            guard e.type == "node", let lat = e.lat, let lon = e.lon,
                  (-90...90).contains(lat), (-180...180).contains(lon),
                  let tags = e.tags, let kind = kind(of: tags) else { return nil }
            let facing = (tags["camera:direction"] ?? tags["direction"]).flatMap(Double.init)
            return HazardRecord(osmID: e.id, latitude: lat, longitude: lon, kind: kind, direction: facing)
        }
    }

    /// Fetches one tile, waiting and retrying when Overpass says it is busy (HTTP 429/502/503/504).
    /// `sleep` is injectable so tests do not wait; it throws when the task is cancelled, which
    /// ends the retries at once.
    public static func fetch(_ rect: GeoRect, via transport: HTTPTransport,
                             maxAttempts: Int = 4,
                             sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
                                 try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                             }) async throws -> [HazardRecord] {
        var attempt = 0
        while true {
            do {
                let data = try await ProviderSupport.perform(request(for: rect), via: transport, named: "Overpass")
                return try parse(data)
            } catch {
                attempt += 1
                guard attempt < maxAttempts, DownloadRetry.isRetryable(error), !Task.isCancelled else { throw error }
                try await sleep(DownloadRetry.delay(afterAttempt: attempt - 1))
            }
        }
    }
}
