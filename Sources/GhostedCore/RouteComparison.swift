import Foundation

/// The three route choices the planning sheet offers. `lowExposure` is shown as "Private".
public enum RouteOptionKind: String, CaseIterable, Sendable {
    case fastest
    case balanced
    case lowExposure

    public var title: String {
        switch self {
        case .fastest: return "Fastest"
        case .balanced: return "Balanced"
        case .lowExposure: return "Private"
        }
    }
}

/// One route option, scored against the camera index.
public struct ScoredRoute: Sendable {
    public let kind: RouteOptionKind
    public let candidate: RouteCandidate
    /// Cameras whose geofence the route enters, one per camera, ordered along the route.
    public let hits: [CameraHit]
    /// Pass-through waypoints the avoidance search inserted (empty for provider alternatives).
    public let vias: [Coordinate]
    /// Set when this option is the same route as an earlier one, so the UI can say so instead of
    /// pretending to offer a choice.
    public let sameAs: RouteOptionKind?

    public init(kind: RouteOptionKind, candidate: RouteCandidate, hits: [CameraHit],
                vias: [Coordinate] = [], sameAs: RouteOptionKind? = nil) {
        self.kind = kind
        self.candidate = candidate
        self.hits = hits
        self.vias = vias
        self.sameAs = sameAs
    }

    public var cameraCount: Int { hits.count }
    public var durationSeconds: Double { candidate.durationSeconds }
    public var distanceMeters: Double { candidate.distanceMeters }

    /// How much longer this route takes than `other`, as short text such as "+4 min", or nil when
    /// the difference is under a minute (not worth showing) or this route is not slower.
    public func timeCostText(versus other: ScoredRoute) -> String? {
        let minutes = Int(((durationSeconds - other.durationSeconds) / 60).rounded())
        guard minutes >= 1 else { return nil }
        if minutes < 60 { return "+\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "+\(h) h" : "+\(h) h \(m) min"
    }
}

/// Builds the Fastest / Balanced / Private comparison from provider alternatives and an optional
/// avoidance result. Pure and clock-free so it can be tested on any host.
///
/// - Fastest: the shortest-duration provider alternative.
/// - Balanced: the provider alternative with the fewest camera hits, ties broken by duration.
/// - Private: whichever of the avoidance result and the alternatives has the fewest camera hits,
///   ties broken by duration. Avoidance detours are not always better than an alternative the
///   provider already offered, so they compete on the same terms.
public enum RouteComparison {

    /// - Parameters:
    ///   - alternatives: what the provider returned for the plain origin→destination request.
    ///   - avoided: the `AvoidanceRouter` result and its waypoints, when avoidance ran.
    ///   - analyzer: scores exposure. `nil` (no camera index) collapses the result to one option.
    ///   - anchors: origin and destination. Cameras within the radius of either are ignored, the
    ///     same rule `AvoidanceRouter` uses, because no detour can avoid them.
    /// - Returns: options in display order. Empty only when `alternatives` is empty and there is
    ///   no avoided route.
    public static func options(alternatives: [RouteCandidate],
                               avoided: (route: RouteCandidate, vias: [Coordinate])?,
                               analyzer: ExposureAnalyzer?,
                               anchors: [Coordinate]) -> [ScoredRoute] {
        func score(_ r: RouteCandidate) -> [CameraHit] {
            guard let analyzer, r.polyline.count > 1 else { return [] }
            return analyzer.hits(along: RoutePath(r.polyline), ignoringNear: anchors)
        }

        var pool: [(route: RouteCandidate, vias: [Coordinate], hits: [CameraHit])] =
            alternatives.filter { $0.polyline.count > 1 }.map { ($0, [], score($0)) }

        guard let fastest = pool.min(by: { $0.route.durationSeconds < $1.route.durationSeconds }) else {
            guard let avoided, avoided.route.polyline.count > 1 else { return [] }
            return [ScoredRoute(kind: .fastest, candidate: avoided.route,
                                hits: score(avoided.route), vias: avoided.vias)]
        }
        let first = ScoredRoute(kind: .fastest, candidate: fastest.route, hits: fastest.hits)
        guard analyzer != nil else { return [first] }

        func better(_ a: (route: RouteCandidate, vias: [Coordinate], hits: [CameraHit]),
                    _ b: (route: RouteCandidate, vias: [Coordinate], hits: [CameraHit])) -> Bool {
            if a.hits.count != b.hits.count { return a.hits.count < b.hits.count }
            return a.route.durationSeconds < b.route.durationSeconds
        }

        let balancedPick = pool.min(by: better) ?? fastest
        if let avoided, avoided.route.polyline.count > 1 {
            pool.append((avoided.route, avoided.vias, score(avoided.route)))
        }
        let privatePick = pool.min(by: better) ?? balancedPick

        var result = [first]
        var seen: [(RouteOptionKind, [Coordinate])] = [(.fastest, fastest.route.polyline)]
        for (kind, pick) in [(RouteOptionKind.balanced, balancedPick), (.lowExposure, privatePick)] {
            let same = seen.first { $0.1 == pick.route.polyline }?.0
            result.append(ScoredRoute(kind: kind, candidate: pick.route, hits: pick.hits,
                                      vias: pick.vias, sameAs: same))
            if same == nil { seen.append((kind, pick.route.polyline)) }
        }
        return result
    }
}
