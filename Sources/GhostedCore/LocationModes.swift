// How the simulated position moves, and how the real and simulated positions are presented
// together. Pure logic with no clock and no CoreLocation, so it is testable on any host.

import Foundation

/// The four ways the app can put the phone somewhere else.
public enum LocationMode: String, CaseIterable, Sendable, Codable {
    /// Jump to a point and hold there.
    case teleport
    /// Follow a road route at walking pace.
    case walk
    /// Move in a straight line at a steady speed, ignoring roads.
    case fly
    /// Follow a road route at driving pace, with camera avoidance.
    case drive

    public var title: String {
        switch self {
        case .teleport: return "Teleport"
        case .walk: return "Walk"
        case .fly: return "Fly"
        case .drive: return "Drive"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .teleport: return "scope"
        case .walk: return "figure.walk"
        case .fly: return "airplane"
        case .drive: return "car.fill"
        }
    }

    /// The pace used while moving. `nil` for teleport, which does not move.
    public var travel: TravelMode? {
        switch self {
        case .teleport: return nil
        case .walk: return .walking
        case .fly: return .flying
        case .drive: return .driving
        }
    }

    /// Whether the path comes from the routing service (and so needs the network).
    public var usesRoadRoute: Bool { self == .walk || self == .drive }

    /// Whether the path avoids cameras. Only meaningful for road routes.
    public var comparesCameras: Bool { self == .drive }

    /// Speed multipliers offered before starting. A flight of hundreds of kilometres at 1× would
    /// take hours, so fly offers faster steps.
    public var multiplierChoices: [Double] {
        self == .fly ? [1, 5, 10, 25] : [1, 2, 5, 10]
    }
}

/// A straight-line path between two points, for fly mode.
public enum StraightLine {
    /// Spacing of the intermediate points, so the map overlay and camera analysis follow the
    /// curve of the great circle instead of cutting across it.
    public static let spacing: Double = 250
    /// A cap on points for very long flights.
    public static let maxPoints = 2000

    public static func polyline(from a: Coordinate, to b: Coordinate) -> [Coordinate] {
        let total = Geo.haversine(a, b)
        guard total > 1 else { return [a, b] }
        let steps = min(maxPoints - 1, max(1, Int((total / spacing).rounded(.up))))
        let bearing = Geo.bearing(a, b)
        var points = [a]
        for i in 1..<steps {
            points.append(Geo.destination(from: a, bearing: bearing, meters: total * Double(i) / Double(steps)))
        }
        points.append(b)
        return points
    }

    /// A route candidate flown at `mode`'s speed (default `.flying`).
    public static func candidate(from a: Coordinate, to b: Coordinate,
                                 travel: TravelMode = .flying) -> RouteCandidate {
        let line = polyline(from: a, to: b)
        let distance = Geo.haversine(a, b)
        return RouteCandidate(polyline: line, distanceMeters: distance,
                              durationSeconds: distance / travel.speed)
    }
}

extension RouteCandidate {
    /// This route with live traffic applied: the duration stretches by the factor.
    public func applying(traffic: TrafficCondition) -> RouteCandidate {
        guard traffic.isKnown else { return self }
        var copy = self
        copy.traffic = traffic
        copy.durationSeconds = durationSeconds * traffic.factor
        return copy
    }

    /// A driving profile that follows this route's road speeds and traffic.
    public func drivingProfile(multiplier: Double = 1) -> MovementProfile {
        .driving(distance: distanceMeters, duration: durationSeconds, samples: speedSamples,
                 traffic: traffic, multiplier: multiplier)
    }

    /// The same road geometry paced for `travel`. A provider's duration assumes driving, which
    /// would make a walk look absurdly short.
    public func paced(for travel: TravelMode) -> RouteCandidate {
        RouteCandidate(polyline: polyline, distanceMeters: distanceMeters,
                       durationSeconds: distanceMeters / travel.speed, steps: steps)
    }
}

/// A fix from the phone's real GPS.
public struct RealFix: Equatable, Sendable, Codable {
    public var coordinate: Coordinate
    /// Radius of the uncertainty circle in metres; negative means invalid.
    public var horizontalAccuracy: Double
    public var timestamp: Date
    /// Direction of travel in degrees from true north, when the phone is moving. Older stored
    /// fixes decode without it.
    public var course: Double?
    /// Ground speed in metres per second, when the phone reports a valid one. Older stored fixes
    /// decode without it.
    public var speed: Double?

    public init(coordinate: Coordinate, horizontalAccuracy: Double, timestamp: Date, course: Double? = nil,
                speed: Double? = nil) {
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
        self.course = course
        self.speed = speed
    }
}

/// What the map and the status card should say about the real and simulated positions.
///
/// While a simulation runs, iOS reports the *simulated* position to every app, this one
/// included, so the real fix can only be the last one taken before the simulation began. The
/// presentation says so rather than drawing a stale dot as if it were live.
public struct LocationPresentation: Equatable, Sendable {
    public var real: RealFix?
    public var simulated: Coordinate?

    public init(real: RealFix?, simulated: Coordinate?) {
        self.real = real
        self.simulated = simulated
    }

    public var isSimulating: Bool { simulated != nil }
    /// A fix older than this is history, not where the phone is.
    public static let freshness: TimeInterval = 120

    /// A real dot is live only when nothing is being simulated and the fix is recent. A fix
    /// restored from the last launch is never live until a new one arrives.
    public func realIsLive(now: Date = Date()) -> Bool {
        guard let real, simulated == nil else { return false }
        return now.timeIntervalSince(real.timestamp) <= Self.freshness
    }

    /// The real position if it is recent enough to start a trip from.
    public static func freshCoordinate(_ fix: RealFix?, now: Date = Date()) -> Coordinate? {
        guard let fix, now.timeIntervalSince(fix.timestamp) <= freshness else { return nil }
        return fix.coordinate
    }
    public var showsRealMarker: Bool { real != nil }
    public var showsSimulatedMarker: Bool { simulated != nil }

    /// Metres between the real and the simulated position, when both are known.
    public var separation: Double? {
        guard let real, let simulated else { return nil }
        return Geo.haversine(real.coordinate, simulated)
    }

    /// "±8 m" for a good fix, "±1.2 km" for a coarse one, nil when invalid.
    public var accuracyText: String? {
        guard let a = real?.horizontalAccuracy, a >= 0 else { return nil }
        return "±" + Format.distance(a)
    }

    /// True when the fix is too coarse to be called precise (reduced accuracy, or indoors).
    public var realIsCoarse: Bool { (real?.horizontalAccuracy ?? 0) > 100 }

    public func realAge(now: Date = Date()) -> TimeInterval? {
        real.map { max(0, now.timeIntervalSince($0.timestamp)) }
    }

    public var title: String {
        switch (real, simulated) {
        case (nil, nil): return "Locating you…"
        case (_?, nil): return "Your real location"
        case (_, _?): return "Simulating a location"
        }
    }

    public func detail(now: Date = Date()) -> String {
        switch (real, simulated) {
        case (nil, nil):
            return "Allow location access to see your exact position on the map."
        case let (real?, nil):
            return [accuracyText, real.horizontalAccuracy < 0 ? "no fix yet" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case (nil, let sim?):
            return Format.coordinate(sim)
        case let (_?, sim?):
            var parts = [Format.coordinate(sim)]
            if let d = separation { parts.append("\(Format.distance(d)) from your real position") }
            if let age = realAge(now: now), age > 60 {
                parts.append("real fix \(Format.duration(age)) old")
            }
            return parts.joined(separator: " · ")
        }
    }
}
