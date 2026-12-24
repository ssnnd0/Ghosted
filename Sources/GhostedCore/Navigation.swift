// Turn-by-turn guidance: provider maneuvers -> `RouteStep`, and a guide that follows a position
// along the route. Portable (no CoreLocation / UIKit), so it is unit-tested on Linux.
//
// Nothing here invents a turn. A route whose provider returned no steps yields a guide with no
// maneuvers; callers fall back to "follow the route" rather than fabricating directions.

import Foundation

public enum ManeuverKind: String, Sendable, Codable, Equatable {
    case depart, arrive, turn, newName, continueStraight, merge, onRamp, offRamp, fork, endOfRoad
    case roundabout, uturn, other
}

public enum ManeuverDirection: String, Sendable, Codable, Equatable {
    case left, right, slightLeft, slightRight, sharpLeft, sharpRight, straight, uturn

    public var isLeft: Bool { self == .left || self == .slightLeft || self == .sharpLeft }
    public var isRight: Bool { self == .right || self == .slightRight || self == .sharpRight }
}

/// One maneuver: what to do at `location`.
public struct RouteStep: Sendable, Codable, Equatable {
    public var kind: ManeuverKind
    public var direction: ManeuverDirection?
    /// The road entered by this maneuver (empty when unnamed).
    public var streetName: String
    /// Where the maneuver happens.
    public var location: Coordinate
    /// Roundabout exit number, when the provider gave one.
    public var exit: Int?

    public init(kind: ManeuverKind, direction: ManeuverDirection? = nil, streetName: String = "",
                location: Coordinate, exit: Int? = nil) {
        self.kind = kind
        self.direction = direction
        self.streetName = streetName
        self.location = location
        self.exit = exit
    }

    private var onto: String { streetName.isEmpty ? "" : " onto \(streetName)" }

    /// Plain-English instruction, built here so all providers read the same.
    public var instruction: String {
        let d = direction
        switch kind {
        case .depart:
            return streetName.isEmpty ? "Start driving" : "Start on \(streetName)"
        case .arrive:
            if d?.isLeft == true { return "Arrive at your destination, on the left" }
            if d?.isRight == true { return "Arrive at your destination, on the right" }
            return "Arrive at your destination"
        case .turn, .endOfRoad:
            let lead = kind == .endOfRoad ? "At the end of the road, " : ""
            switch d {
            case .some(.left): return lead + (kind == .endOfRoad ? "turn left" : "Turn left") + onto
            case .some(.right): return lead + (kind == .endOfRoad ? "turn right" : "Turn right") + onto
            case .some(.slightLeft): return lead + (kind == .endOfRoad ? "bear left" : "Bear left") + onto
            case .some(.slightRight): return lead + (kind == .endOfRoad ? "bear right" : "Bear right") + onto
            case .some(.sharpLeft): return lead + (kind == .endOfRoad ? "turn sharp left" : "Turn sharp left") + onto
            case .some(.sharpRight): return lead + (kind == .endOfRoad ? "turn sharp right" : "Turn sharp right") + onto
            case .some(.uturn): return "Make a U-turn"
            default: return "Continue" + onto
            }
        case .uturn:
            return "Make a U-turn"
        case .newName, .continueStraight, .other:
            if let d, d != .straight {
                let word = d.isLeft ? "left" : (d.isRight ? "right" : "straight")
                if d != .uturn && word != "straight" { return "Bear \(word)" + onto }
            }
            return streetName.isEmpty ? "Continue straight" : "Continue onto \(streetName)"
        case .merge:
            return "Merge" + onto
        case .onRamp:
            return "Take the ramp" + onto
        case .offRamp:
            return "Take the exit" + onto
        case .fork:
            let side = (d?.isLeft == true) ? "left" : ((d?.isRight == true) ? "right" : "")
            return side.isEmpty ? "Take the fork" + onto : "Keep \(side) at the fork" + onto
        case .roundabout:
            if let exit {
                return "At the roundabout, take the \(Self.ordinal(exit)) exit" + onto
            }
            return "Enter the roundabout" + onto
        }
    }

    /// Map-free SF Symbol name for the maneuver arrow.
    public var symbolName: String {
        switch kind {
        case .arrive: return "flag.checkered"
        case .depart: return "arrow.up"
        case .roundabout: return "arrow.triangle.turn.up.right.circle"
        case .merge: return "arrow.triangle.merge"
        case .fork: return "arrow.triangle.branch"
        case .uturn: return "arrow.uturn.left"
        default: break
        }
        switch direction {
        case .some(.left), .some(.sharpLeft): return "arrow.turn.up.left"
        case .some(.right), .some(.sharpRight): return "arrow.turn.up.right"
        case .some(.slightLeft): return "arrow.up.left"
        case .some(.slightRight): return "arrow.up.right"
        case .some(.uturn): return "arrow.uturn.left"
        default: return "arrow.up"
        }
    }

    static func ordinal(_ n: Int) -> String {
        switch n {
        case 1: return "1st"
        case 2: return "2nd"
        case 3: return "3rd"
        default: return "\(n)th"
        }
    }
}

// MARK: - Guidance

/// When a spoken prompt is due for the upcoming maneuver.
public struct GuidancePrompt: Sendable, Equatable {
    public enum Stage: Int, Sendable { case far = 0, near = 1, now = 2 }
    public var stepIndex: Int
    public var stage: Stage
    public var distanceMeters: Double
}

public struct GuidanceState: Sendable, Equatable {
    /// Index into the route's steps of the maneuver ahead; nil with no steps.
    public var nextIndex: Int?
    public var next: RouteStep?
    /// The maneuver after `next`, for a "then ..." hint.
    public var following: RouteStep?
    public var distanceToNextMeters: Double
    public var remainingMeters: Double
    public var remainingSeconds: Double
    /// Metres between the position and the route line.
    public var offsetMeters: Double
    public var isOffRoute: Bool
    public var hasArrived: Bool
    public var prompt: GuidancePrompt?
}

/// Follows a position along a route. Value type: feed it fixes with `update`.
public struct NavigationGuide: Sendable {
    public let route: RouteCandidate
    /// Beyond this many metres from the line, three fixes in a row mean the driver left the route.
    public var offRouteMeters: Double
    public var arrivalMeters: Double
    /// Prompt distances, far to near. `now` fires at `nowMeters`.
    public var farMeters: Double = 800
    public var nearMeters: Double = 250
    public var nowMeters: Double = 40

    private let path: RoutePath
    private let stepAlong: [Double]
    private var cursor = 0
    private var offStreak = 0
    private var announced: [Int: Int] = [:]    // step index -> highest stage announced

    public init(route: RouteCandidate, offRouteMeters: Double = 45, arrivalMeters: Double = 25) {
        self.route = route
        self.offRouteMeters = offRouteMeters
        self.arrivalMeters = arrivalMeters
        let path = RoutePath(route.polyline)
        self.path = path
        var running = 0.0
        self.stepAlong = route.steps.map { step in
            // A provider's maneuver point can project slightly backwards; keep the list monotonic.
            running = max(running, path.along(step.location))
            return running
        }
    }

    public var hasSteps: Bool { !route.steps.isEmpty }
    public var totalMeters: Double { path.length }

    /// Metres along the route of step `i`.
    public func along(ofStep i: Int) -> Double { stepAlong[i] }

    public mutating func update(position: Coordinate) -> GuidanceState {
        let offset = crossTrack(position)
        let along = path.along(position)
        offStreak = offset > offRouteMeters ? offStreak + 1 : 0
        let remaining = max(0, path.length - along)
        let seconds = path.length > 0 ? route.durationSeconds * remaining / path.length : 0
        let steps = route.steps

        // Advance past maneuvers already taken (with a little slack so "now" is still shown
        // as the driver reaches the point). Never move backwards.
        while cursor < steps.count - 1, stepAlong[cursor] < along - 15, steps[cursor].kind != .arrive {
            cursor += 1
        }
        // Skip the depart step: it describes where we start, not something to do.
        if cursor < steps.count, steps[cursor].kind == .depart, cursor + 1 < steps.count { cursor += 1 }

        var next: RouteStep?
        var following: RouteStep?
        var distance = remaining
        var nextIndex: Int?
        if !steps.isEmpty, cursor < steps.count {
            nextIndex = cursor
            next = steps[cursor]
            distance = max(0, stepAlong[cursor] - along)
            if cursor + 1 < steps.count { following = steps[cursor + 1] }
        }
        // Near the end of the line *and* near the destination: a fix far off the road can
        // project onto the final segment without the driver being anywhere close.
        let arrived = remaining <= arrivalMeters
            && (route.polyline.last.map { Geo.haversine(position, $0) <= arrivalMeters * 2 } ?? true)

        var prompt: GuidancePrompt?
        if let i = nextIndex, !arrived, offStreak == 0 {
            let stage: GuidancePrompt.Stage?
            if distance <= nowMeters { stage = .now }
            else if distance <= nearMeters { stage = .near }
            else if distance <= farMeters { stage = .far }
            else { stage = nil }
            if let stage, stage.rawValue > (announced[i] ?? -1) {
                announced[i] = stage.rawValue
                // Entering a short leg at the near stage must not also replay the far one.
                prompt = GuidancePrompt(stepIndex: i, stage: stage, distanceMeters: distance)
            }
        }
        return GuidanceState(nextIndex: nextIndex, next: next, following: following,
                             distanceToNextMeters: distance, remainingMeters: remaining,
                             remainingSeconds: seconds, offsetMeters: offset,
                             isOffRoute: offStreak >= 3, hasArrived: arrived, prompt: prompt)
    }

    private func crossTrack(_ p: Coordinate) -> Double {
        guard path.points.count > 1 else { return 0 }
        var best = Double.infinity
        for i in 0..<(path.points.count - 1) {
            best = min(best, Geo.distance(from: p, toSegment: path.points[i], path.points[i + 1]).meters)
        }
        return best
    }
}

// MARK: - Provider mapping

enum StepMapping {
    /// OSRM `maneuver.type` + `modifier` -> kind and direction.
    static func osrm(type: String, modifier: String?, exit: Int?, name: String, location: Coordinate) -> RouteStep? {
        let direction = modifier.flatMap(osrmDirection)
        let kind: ManeuverKind
        switch type {
        case "depart": kind = .depart
        case "arrive": kind = .arrive
        case "turn": kind = .turn
        case "new name": kind = .newName
        case "continue": kind = .continueStraight
        case "merge": kind = .merge
        case "on ramp": kind = .onRamp
        case "off ramp": kind = .offRamp
        case "fork": kind = .fork
        case "end of road": kind = .endOfRoad
        case "roundabout", "rotary": kind = .roundabout
        case "roundabout turn": kind = .turn
        case "exit roundabout", "exit rotary":
            // The entry step already told the driver which exit to take.
            return nil
        case "notification": return nil
        default: kind = .other
        }
        let finalKind = (kind == .turn && direction == .uturn) ? ManeuverKind.uturn : kind
        return RouteStep(kind: finalKind, direction: direction, streetName: name, location: location, exit: exit)
    }

    static func osrmDirection(_ s: String) -> ManeuverDirection? {
        switch s {
        case "left": return .left
        case "right": return .right
        case "slight left": return .slightLeft
        case "slight right": return .slightRight
        case "sharp left": return .sharpLeft
        case "sharp right": return .sharpRight
        case "straight": return .straight
        case "uturn": return .uturn
        default: return nil
        }
    }

    /// Valhalla maneuver type numbers (docs: "maneuver types").
    static func valhalla(type: Int, name: String, exit: Int?, location: Coordinate) -> RouteStep? {
        func s(_ k: ManeuverKind, _ d: ManeuverDirection? = nil) -> RouteStep {
            RouteStep(kind: k, direction: d, streetName: name, location: location, exit: exit)
        }
        switch type {
        case 1, 2, 3: return s(.depart)
        case 4: return s(.arrive)
        case 5: return s(.arrive, .right)
        case 6: return s(.arrive, .left)
        case 7: return s(.newName)
        case 8, 22: return s(.continueStraight, .straight)
        case 9: return s(.turn, .slightRight)
        case 10: return s(.turn, .right)
        case 11: return s(.turn, .sharpRight)
        case 12, 13: return s(.uturn, .uturn)
        case 14: return s(.turn, .sharpLeft)
        case 15: return s(.turn, .left)
        case 16: return s(.turn, .slightLeft)
        case 17: return s(.onRamp, .straight)
        case 18: return s(.onRamp, .right)
        case 19: return s(.onRamp, .left)
        case 20: return s(.offRamp, .right)
        case 21: return s(.offRamp, .left)
        case 23: return s(.fork, .right)
        case 24: return s(.fork, .left)
        case 25, 37, 38: return s(.merge)
        case 26: return s(.roundabout)
        default: return nil          // exits from roundabouts, ferries, transit: nothing to say
        }
    }

    /// GraphHopper instruction `sign`.
    static func graphHopper(sign: Int, name: String, exit: Int?, location: Coordinate) -> RouteStep? {
        func s(_ k: ManeuverKind, _ d: ManeuverDirection? = nil) -> RouteStep {
            RouteStep(kind: k, direction: d, streetName: name, location: location, exit: exit)
        }
        switch sign {
        case -98, -8, 8: return s(.uturn, .uturn)
        case -7: return s(.fork, .left)
        case 7: return s(.fork, .right)
        case -3: return s(.turn, .sharpLeft)
        case -2: return s(.turn, .left)
        case -1: return s(.turn, .slightLeft)
        case 0: return s(.continueStraight, .straight)
        case 1: return s(.turn, .slightRight)
        case 2: return s(.turn, .right)
        case 3: return s(.turn, .sharpRight)
        case 4: return s(.arrive)
        case 6: return s(.roundabout)
        default: return nil          // via points (5) and roundabout exits (-6)
        }
    }
}

// MARK: - Spoken text

/// What the voice says. Kept out of the UI layer so the wording is tested.
public enum NavigationSpeech {
    /// "300 metres", "1.5 kilometres" — rounded the way a person would say it.
    public static func distance(_ meters: Double, imperial: Bool = false) -> String {
        guard meters.isFinite else { return "" }
        if imperial { return imperialDistance(meters) }
        if meters < 1000 {
            let n = max(50, Int((meters / 50).rounded()) * 50)
            return n >= 1000 ? "1 kilometre" : "\(n) metres"
        }
        let km = (meters / 100).rounded() / 10
        if km == km.rounded() { return "\(Int(km)) kilometre\(km == 1 ? "" : "s")" }
        return String(format: "%.1f kilometres", km)
    }

    /// "300 feet", "0.5 miles", "1 mile" — feet below roughly a fifth of a mile.
    private static func imperialDistance(_ meters: Double) -> String {
        let feet = meters * 3.28084
        if feet < 1000 {
            let n = max(50, Int((feet / 50).rounded()) * 50)
            if n < 1000 { return "\(n) feet" }
        }
        let miles = (meters / 1609.344 * 10).rounded() / 10
        if miles == miles.rounded() { return "\(Int(miles)) mile\(miles == 1 ? "" : "s")" }
        return String(format: "%.1f miles", miles)
    }

    public static func text(for prompt: GuidancePrompt, step: RouteStep, imperial: Bool = false) -> String {
        let instruction = step.instruction
        switch prompt.stage {
        case .now:
            return instruction
        case .far, .near:
            return "In \(distance(prompt.distanceMeters, imperial: imperial)), " + instruction.prefix(1).lowercased() + instruction.dropFirst()
        }
    }
}
