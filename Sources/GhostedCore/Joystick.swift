// Manual movement: the joystick mode every competing location changer ships, plus the travel
// presets (walk / run / cycle / drive) they pair it with.
//
// Pure state, no clock. The caller says how much time passed, which keeps it testable and keeps
// the 1 Hz cadence the architecture notes ask for in one place (`RouteStreamer`).

import Foundation

public enum TravelMode: String, CaseIterable, Sendable, Codable {
    case walking, running, cycling, driving, flying

    /// Typical speed in m/s at full stick deflection.
    public var speed: Double {
        switch self {
        case .walking: return 1.4
        case .running: return 3.0
        case .cycling: return 5.5
        case .driving: return 13.4
        case .flying: return 100
        }
    }

    /// Movement-simulator profile for route playback in this mode.
    public var profile: MovementProfile {
        switch self {
        case .walking:
            return MovementProfile(cruiseSpeed: speed, maxAccel: 0.8, comfortableDecel: 1.0,
                                   stopsPerKm: 0, turnSpeed: 1.2, turnAngleThreshold: 60,
                                   speedNoiseSD: 0.15, lateralNoiseSD: 1.0)
        case .running:
            return MovementProfile(cruiseSpeed: speed, maxAccel: 1.2, comfortableDecel: 1.5,
                                   stopsPerKm: 0, turnSpeed: 2.2, turnAngleThreshold: 60,
                                   speedNoiseSD: 0.25, lateralNoiseSD: 1.0)
        case .cycling:
            return MovementProfile(cruiseSpeed: speed, maxAccel: 1.0, comfortableDecel: 2.0,
                                   stopsPerKm: 0.3, stopDwellMin: 4, stopDwellMax: 20,
                                   turnSpeed: 3.0, turnAngleThreshold: 50,
                                   speedNoiseSD: 0.4, lateralNoiseSD: 1.2)
        case .driving:
            return MovementProfile()
        case .flying:
            // A straight line has no signals or corners: cruise at a steady speed with a gentle
            // wobble, accelerate quickly and never slow for a "turn".
            return MovementProfile(cruiseSpeed: speed, maxAccel: 10, comfortableDecel: 10,
                                   stopsPerKm: 0, turnSpeed: speed, turnAngleThreshold: 181,
                                   speedNoiseSD: 1.5, lateralNoiseSD: 0)
        }
    }
}

public struct Joystick: Sendable {
    public private(set) var position: Coordinate
    /// Degrees clockwise from north; the last direction the stick pointed.
    public private(set) var heading: Double
    public var mode: TravelMode

    /// Longest single step honoured. A stalled app that wakes up after a minute must not turn
    /// into a one-tick teleport: apps downstream would read it as an impossible speed.
    public static let maxStep: Double = 5

    private var deflection: Double = 0

    public init(start: Coordinate, mode: TravelMode = .walking, heading: Double = 0) {
        self.position = start
        self.mode = mode
        self.heading = Joystick.normalise(heading)
    }

    /// Points the stick. `deflection` is 0 (centred) to 1 (full); anything else is clamped.
    public mutating func steer(toward bearing: Double, deflection: Double) {
        guard bearing.isFinite, deflection.isFinite else { return }
        heading = Joystick.normalise(bearing)
        self.deflection = min(1, max(0, deflection))
    }

    public mutating func release() { deflection = 0 }

    /// Jumps to a new place and keeps the heading.
    public mutating func teleport(to coordinate: Coordinate) {
        position = coordinate
        deflection = 0
    }

    /// Advances `dt` seconds (clamped to `0...maxStep`) and returns the new position.
    @discardableResult
    public mutating func step(dt: Double) -> Coordinate {
        guard dt.isFinite, dt > 0, deflection > 0 else { return position }
        let seconds = min(dt, Joystick.maxStep)
        let meters = mode.speed * deflection * seconds
        position = Geo.destination(from: position, bearing: heading, meters: meters)
        return position
    }

    /// Turns a touch offset from the pad centre into a stick reading. `dx` is to the right and
    /// `dy` is down, as on screen. Returns nil for a non-finite offset or a zero-size pad.
    /// Deflection reaches 1 at `radius` and stays there beyond it; a small dead zone in the
    /// middle reads as centred so a resting thumb does not creep.
    public static func reading(dx: Double, dy: Double, radius: Double,
                               deadZone: Double = 0.12) -> (bearing: Double, deflection: Double)? {
        guard dx.isFinite, dy.isFinite, radius.isFinite, radius > 0 else { return nil }
        let distance = (dx * dx + dy * dy).squareRoot()
        let fraction = min(1, distance / radius)
        guard fraction > deadZone else { return (0, 0) }
        // Screen up is north, right is east.
        let bearing = normalise(atan2(dx, -dy) * 180 / .pi)
        let eased = (fraction - deadZone) / (1 - deadZone)
        return (bearing, eased)
    }

    private static func normalise(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}
