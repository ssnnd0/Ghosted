import Foundation

// Traffic: how much slower than free-flow a route is right now, and how a simulated drive
// should move because of it.
//
// Two separate sources feed it, and they are honest about different things:
//   * OSRM's per-road speed annotations say how fast each stretch is *normally* driven
//     (motorway vs. residential), so a simulated drive speeds up and slows down with the road.
//   * A live ETA (Apple's, on iOS) says how much slower the whole trip is *today*. It is applied
//     as one factor; it does not say which stretch is jammed.
// Nothing here talks to the network, so it all runs under `swift test`.

/// How congested a route is, as the ratio of expected travel time to free-flow travel time.
public struct TrafficCondition: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable, CaseIterable {
        case freeFlow, light, moderate, heavy, severe

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .freeFlow: return "Clear"
            case .light: return "Light traffic"
            case .moderate: return "Moderate traffic"
            case .heavy: return "Heavy traffic"
            case .severe: return "Standstill"
            }
        }
    }

    /// expected / free-flow time. 1 = no delay, 2 = twice as long. Clamped to 0.6...4.
    public let factor: Double
    /// False when no live source answered. `factor` is then 1 and the UI says "unavailable"
    /// instead of claiming the road is clear.
    public let isKnown: Bool

    public static let unknown = TrafficCondition(factor: 1, isKnown: false)

    public init(factor: Double, isKnown: Bool = true) {
        self.factor = factor.isFinite ? min(4, max(0.6, factor)) : 1
        self.isKnown = isKnown && factor.isFinite
    }

    /// From a live expected time and the same trip's free-flow time. Returns `.unknown` for
    /// nonsense inputs (zero or negative durations).
    public static func from(expected: Double, freeFlow: Double) -> TrafficCondition {
        guard expected > 0, freeFlow > 0, expected.isFinite, freeFlow.isFinite else { return .unknown }
        return TrafficCondition(factor: expected / freeFlow)
    }

    public var level: Level {
        switch factor {
        case ..<1.15: return .freeFlow
        case ..<1.35: return .light
        case ..<1.7: return .moderate
        case ..<2.4: return .heavy
        default: return .severe
        }
    }

    public var title: String { isKnown ? level.title : "Traffic unavailable" }

    /// Extra minutes against free-flow for a trip of `freeFlowSeconds`, rounded; 0 when none or unknown.
    public func delayMinutes(freeFlowSeconds: Double) -> Int {
        guard isKnown, factor > 1 else { return 0 }
        return Int((freeFlowSeconds * (factor - 1) / 60).rounded())
    }
}

/// Typical speed on one stretch of a route, from the routing engine.
public struct SpeedSample: Sendable, Equatable {
    public var distance: Double   // metres this sample covers
    public var speed: Double      // m/s
    public init(distance: Double, speed: Double) {
        self.distance = distance
        self.speed = speed
    }
}

/// A stretch of the route driven at its own cruise speed.
public struct SpeedZone: Sendable, Equatable {
    public var start: Double      // metres along the route
    public var end: Double
    public var speed: Double      // m/s
    public init(start: Double, end: Double, speed: Double) {
        self.start = start
        self.end = end
        self.speed = speed
    }
}

extension MovementProfile {
    /// Cruise speed `s` metres into the route: the zone's own speed, else the profile's flat one.
    public func cruise(at s: Double) -> Double {
        guard !speedZones.isEmpty else { return cruiseSpeed }
        // Binary search for the last zone starting at or before s.
        var lo = 0, hi = speedZones.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if speedZones[mid].start <= s { lo = mid } else { hi = mid - 1 }
        }
        let zone = speedZones[lo]
        return s < zone.start || s > zone.end + 1 ? cruiseSpeed : zone.speed
    }

    /// A driving profile that fits one route: it follows the road's own speeds and takes about as
    /// long as `duration` says, with more and longer stops (and a bumpier speed) the heavier
    /// the traffic.
    ///
    /// `duration` should already include traffic. Cruising is calibrated to ~85% of it so the
    /// stops the simulator adds on top bring the whole drive back to about `duration`.
    public static func driving(distance: Double, duration: Double,
                               samples: [SpeedSample] = [], traffic: TrafficCondition = .unknown,
                               multiplier: Double = 1) -> MovementProfile {
        var profile = MovementProfile()
        profile.multiplier = multiplier
        guard distance > 50, duration > 5, distance.isFinite, duration.isFinite else { return profile }

        let drivingTime = duration * 0.85
        let average = min(35, max(2.5, distance / drivingTime))
        profile.cruiseSpeed = average

        // Heavier traffic: more stop-and-go, longer waits, a rougher speed.
        let jam = traffic.isKnown ? min(3, max(1, traffic.factor)) : 1
        profile.stopsPerKm = 0.5 * jam
        profile.stopDwellMax = 40 * min(2, jam)
        profile.speedNoiseSD = min(1.8, 0.8 * jam.squareRoot())

        let zones = zones(from: samples, distance: distance, targetTime: drivingTime)
        if !zones.isEmpty { profile.speedZones = zones }
        return profile
    }

    /// Merges per-edge samples into ~150 m zones (harmonic mean, so a slow edge is not averaged
    /// away) and scales their speeds so crossing them all takes `targetTime`.
    static func zones(from samples: [SpeedSample], distance: Double, targetTime: Double) -> [SpeedZone] {
        let clean = samples.filter { $0.distance > 0 && $0.speed.isFinite && $0.distance.isFinite }
        guard clean.count >= 2, targetTime > 0 else { return [] }

        var raw: [SpeedZone] = []
        var pos = 0.0
        var runStart = 0.0, runDist = 0.0, runTime = 0.0
        for sample in clean {
            let speed = max(1.5, sample.speed)
            runDist += sample.distance
            runTime += sample.distance / speed
            pos += sample.distance
            if runDist >= 150 {
                raw.append(SpeedZone(start: runStart, end: pos, speed: runDist / runTime))
                runStart = pos; runDist = 0; runTime = 0
            }
        }
        if runDist > 0 { raw.append(SpeedZone(start: runStart, end: pos, speed: runDist / runTime)) }
        guard !raw.isEmpty else { return [] }

        // Stretch the samples to the route's real length (they cover the snapped path, which can
        // differ slightly from the drawn polyline) and calibrate to the target time.
        let covered = raw.last!.end
        let lengthScale = covered > 0 ? distance / covered : 1
        let time = raw.reduce(0.0) { $0 + ($1.end - $1.start) * lengthScale / $1.speed }
        guard time > 0 else { return [] }
        let k = time / targetTime
        return raw.map {
            SpeedZone(start: $0.start * lengthScale, end: $0.end * lengthScale,
                      speed: min(36, max(2, $0.speed * k)))
        }
    }
}
