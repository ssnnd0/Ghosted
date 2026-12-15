import Testing
import Foundation
@testable import GhostedCore

@Suite("Traffic and realistic drives")
struct TrafficTests {
    let a = Coordinate(latitude: 40.000, longitude: -74.000)
    let b = Coordinate(latitude: 40.045, longitude: -74.000)   // ~5 km north

    // MARK: Condition

    @Test func factorAndLevels() {
        #expect(TrafficCondition.from(expected: 600, freeFlow: 600).level == .freeFlow)
        #expect(TrafficCondition.from(expected: 780, freeFlow: 600).level == .light)
        #expect(TrafficCondition.from(expected: 900, freeFlow: 600).level == .moderate)
        #expect(TrafficCondition.from(expected: 1200, freeFlow: 600).level == .heavy)
        #expect(TrafficCondition.from(expected: 2400, freeFlow: 600).level == .severe)
    }

    @Test func nonsenseInputsAreUnknownNotClear() {
        #expect(!TrafficCondition.from(expected: 0, freeFlow: 600).isKnown)
        #expect(!TrafficCondition.from(expected: 600, freeFlow: -1).isKnown)
        #expect(!TrafficCondition.from(expected: .infinity, freeFlow: 600).isKnown)
        #expect(TrafficCondition.unknown.title == "Traffic unavailable")
    }

    @Test func factorIsClamped() {
        #expect(TrafficCondition(factor: 50).factor == 4)
        #expect(TrafficCondition(factor: 0.01).factor == 0.6)
    }

    @Test func delayMinutes() {
        let c = TrafficCondition(factor: 1.5)
        #expect(c.delayMinutes(freeFlowSeconds: 1200) == 10)
        #expect(TrafficCondition.unknown.delayMinutes(freeFlowSeconds: 1200) == 0)
        #expect(TrafficCondition(factor: 0.9).delayMinutes(freeFlowSeconds: 1200) == 0)
    }

    @Test func candidateDurationStretches() {
        let r = RouteCandidate(polyline: [a, b], distanceMeters: 5000, durationSeconds: 600)
        let slow = r.applying(traffic: TrafficCondition(factor: 1.5))
        #expect(abs(slow.durationSeconds - 900) < 1e-9)
        #expect(slow.traffic.isKnown)
        #expect(r.applying(traffic: .unknown).durationSeconds == 600)
    }

    // MARK: Profile

    @Test func zonesLookUpBySpeed() {
        var p = MovementProfile()
        p.speedZones = [SpeedZone(start: 0, end: 100, speed: 5),
                        SpeedZone(start: 100, end: 300, speed: 25)]
        #expect(p.cruise(at: 10) == 5)
        #expect(p.cruise(at: 150) == 25)
        #expect(p.cruise(at: 299) == 25)
        #expect(p.cruise(at: 5000) == p.cruiseSpeed)
        #expect(MovementProfile().cruise(at: 77) == MovementProfile().cruiseSpeed)
    }

    func samples(_ pairs: [(Double, Double)]) -> [SpeedSample] {
        pairs.map { SpeedSample(distance: $0.0, speed: $0.1) }
    }

    @Test func zonesCalibrateToTargetTime() {
        // 2 km slow street at 8 m/s, 3 km motorway at 28 m/s.
        let s = samples(Array(repeating: (100.0, 8.0), count: 20) + Array(repeating: (100.0, 28.0), count: 30))
        let zones = MovementProfile.zones(from: s, distance: 5000, targetTime: 400)
        let time = zones.reduce(0.0) { $0 + ($1.end - $1.start) / $1.speed }
        #expect(abs(time - 400) < 8)
        #expect(zones.first!.speed < zones.last!.speed)
        #expect(zones.first!.start == 0)
        #expect(abs(zones.last!.end - 5000) < 1)
    }

    @Test func heavierTrafficMeansMoreStopsAndSlowerDrive() {
        let clear = MovementProfile.driving(distance: 5000, duration: 500, traffic: TrafficCondition(factor: 1))
        let jam = MovementProfile.driving(distance: 5000, duration: 1000, traffic: TrafficCondition(factor: 2))
        #expect(jam.stopsPerKm > clear.stopsPerKm)
        #expect(jam.stopDwellMax > clear.stopDwellMax)
        #expect(jam.cruiseSpeed < clear.cruiseSpeed)
    }

    @Test func degenerateRoutesKeepDefaults() {
        let p = MovementProfile.driving(distance: 0, duration: 0)
        #expect(p.cruiseSpeed == MovementProfile().cruiseSpeed)
        #expect(p.speedZones.isEmpty)
    }

    @Test func tooFewSamplesGiveNoZones() {
        let p = MovementProfile.driving(distance: 5000, duration: 500, samples: samples([(100, 10)]))
        #expect(p.speedZones.isEmpty)
    }

    // MARK: Simulation

    @Test func simulatedDriveFollowsRoadSpeedAndTraffic() {
        let line = StraightLine.polyline(from: a, to: b)
        let path = RoutePath(line)
        // First 40% slow street, rest fast.
        let slow = Int(path.length * 0.4 / 100)
        let fast = Int(path.length / 100) - slow + 1
        let s = samples(Array(repeating: (100.0, 7.0), count: slow) + Array(repeating: (100.0, 25.0), count: fast))
        var profile = MovementProfile.driving(distance: path.length, duration: path.length / 15, samples: s)
        profile.stopsPerKm = 0; profile.speedNoiseSD = 0; profile.lateralNoiseSD = 0
        var sim = MovementSimulator(path: path, profile: profile, seed: 1)

        var early: [Double] = [], late: [Double] = []
        var elapsed = 0.0
        while elapsed < 3000 {
            let u = sim.step(dt: 1)
            elapsed += 1
            let travelled = path.length - u.distanceRemaining
            if travelled > 400 && travelled < path.length * 0.3 { early.append(u.speed) }
            if travelled > path.length * 0.6 && travelled < path.length - 400 { late.append(u.speed) }
            if u.finished { break }
        }
        #expect(sim.finished)
        #expect(!early.isEmpty && !late.isEmpty)
        let avgEarly = early.reduce(0, +) / Double(early.count)
        let avgLate = late.reduce(0, +) / Double(late.count)
        #expect(avgLate > avgEarly * 1.8, "fast road \(avgLate) vs slow street \(avgEarly)")
    }

    @Test func jamTakesLongerThanClearRoad() {
        let path = RoutePath(StraightLine.polyline(from: a, to: b))
        func seconds(factor: Double) -> Double {
            let base = path.length / 14
            let profile = MovementProfile.driving(distance: path.length, duration: base * factor,
                                                  traffic: TrafficCondition(factor: factor))
            var sim = MovementSimulator(path: path, profile: profile, seed: 5)
            var t = 0.0
            while t < 20000 { t += 1; if sim.step(dt: 1).finished { break } }
            return t
        }
        #expect(seconds(factor: 2) > seconds(factor: 1) * 1.4)
    }

    // MARK: OSRM annotations

    @Test func osrmReadsSpeedAnnotations() async throws {
        let line = Geo.encodePolyline([a, b], precision: .p1e6)
        let json = """
        {"code":"Ok","routes":[{"distance":300,"duration":30,"geometry":"\(line)","legs":[{"steps":[],
          "annotation":{"distance":[100,120,80],"speed":[8.5,14,22]}}]}]}
        """
        let transport = StubTransport(json: json)
        let routes = try await OSRMRouteProvider(transport: transport)
            .routes(from: a, to: b, via: [], alternatives: false)
        #expect(transport.requests[0].url.contains("annotations=distance,speed"))
        #expect(routes[0].speedSamples == [SpeedSample(distance: 100, speed: 8.5),
                                           SpeedSample(distance: 120, speed: 14),
                                           SpeedSample(distance: 80, speed: 22)])
    }

    @Test func osrmSkipsMismatchedAnnotation() async throws {
        let line = Geo.encodePolyline([a, b], precision: .p1e6)
        let json = """
        {"code":"Ok","routes":[{"distance":300,"duration":30,"geometry":"\(line)","legs":[{"steps":[],
          "annotation":{"distance":[100,120],"speed":[8.5]}}]}]}
        """
        let routes = try await OSRMRouteProvider(transport: StubTransport(json: json))
            .routes(from: a, to: b, via: [], alternatives: false)
        #expect(routes[0].speedSamples.isEmpty)
    }
}
