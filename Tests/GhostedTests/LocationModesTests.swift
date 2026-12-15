import Testing
import Foundation
@testable import GhostedCore

@Suite("Location modes")
struct LocationModesTests {
    let nyc = Coordinate(latitude: 40.7128, longitude: -74.0060)
    let boston = Coordinate(latitude: 42.3601, longitude: -71.0589)

    @Test("Every mode has a title and symbol; only teleport has no pace")
    func modes() {
        for m in LocationMode.allCases {
            #expect(!m.title.isEmpty && !m.symbol.isEmpty)
            #expect(!m.multiplierChoices.isEmpty)
        }
        #expect(LocationMode.teleport.travel == nil)
        #expect(LocationMode.walk.travel == .walking)
        #expect(LocationMode.fly.travel == .flying)
        #expect(LocationMode.walk.usesRoadRoute && LocationMode.drive.usesRoadRoute)
        #expect(!LocationMode.fly.usesRoadRoute && !LocationMode.teleport.usesRoadRoute)
        #expect(LocationMode.drive.comparesCameras && !LocationMode.walk.comparesCameras)
    }

    @Test("A straight line starts and ends exactly and stays near the great circle")
    func straightLine() {
        let line = StraightLine.polyline(from: nyc, to: boston)
        #expect(line.first == nyc && line.last == boston)
        #expect(line.count > 500 && line.count <= StraightLine.maxPoints)
        // Consecutive points are about one spacing apart and never double back.
        for i in 1..<line.count {
            let d = Geo.haversine(line[i - 1], line[i])
            #expect(d > 0 && d < StraightLine.spacing * 1.2)
        }
        // Summed legs equal the direct distance: no detour.
        let sum = zip(line, line.dropFirst()).reduce(0) { $0 + Geo.haversine($1.0, $1.1) }
        #expect(abs(sum - Geo.haversine(nyc, boston)) < 50)
    }

    @Test("Degenerate and very long lines are safe")
    func straightLineEdges() {
        #expect(StraightLine.polyline(from: nyc, to: nyc).count == 2)
        let far = StraightLine.polyline(from: nyc, to: Coordinate(latitude: -33.87, longitude: 151.21))
        #expect(far.count <= StraightLine.maxPoints && far.last?.latitude == -33.87)
    }

    @Test("Flight duration follows the flying speed; walking re-paces a road route")
    func pacing() {
        let c = StraightLine.candidate(from: nyc, to: boston)
        #expect(abs(c.durationSeconds - c.distanceMeters / TravelMode.flying.speed) < 0.001)
        let drive = RouteCandidate(polyline: [nyc, boston], distanceMeters: 1400, durationSeconds: 100)
        #expect(abs(drive.paced(for: .walking).durationSeconds - 1000) < 0.001)
        #expect(drive.paced(for: .walking).polyline.count == 2)
    }

    @Test("A simulated flight arrives at the destination in about distance / speed")
    func flightSimulation() {
        let end = Geo.destination(from: nyc, bearing: 45, meters: 20_000)
        var sim = MovementSimulator(path: RoutePath(StraightLine.polyline(from: nyc, to: end)),
                                    profile: TravelMode.flying.profile, seed: 7)
        var seconds = 0.0
        var last = sim.step(dt: 1)
        while !last.finished && seconds < 1000 { last = sim.step(dt: 1); seconds += 1 }
        #expect(last.finished)
        #expect(Geo.haversine(last.coordinate, end) < 30)
        #expect(seconds > 150 && seconds < 260)   // 20 km at 100 m/s is 200 s
    }

    @Test("A flight across the antimeridian never sweeps through longitude 0")
    func antimeridian() {
        let a = Coordinate(latitude: 0, longitude: 179.9)
        let b = Coordinate(latitude: 0, longitude: -179.9)
        let path = RoutePath(StraightLine.polyline(from: a, to: b))
        var hint = 0
        for i in 0...20 {
            let p = path.sample(at: path.length * Double(i) / 20, hint: &hint).coordinate
            #expect(abs(p.longitude) > 179)
        }
    }

    @Test("Walking pace is far slower than flying over the same ground")
    func paceOrder() {
        #expect(TravelMode.walking.speed < TravelMode.driving.speed)
        #expect(TravelMode.walking.speed < TravelMode.flying.speed)
        #expect(TravelMode.flying.speed > TravelMode.driving.speed)
        #expect(TravelMode.flying.profile.cruiseSpeed == TravelMode.flying.speed)
    }
}

@Suite("Walking pace")
struct WalkingPaceTests {
    @Test("A walking simulation holds walking speed, not the driving floor")
    func walkingSpeed() {
        let a = Coordinate(latitude: 40.7128, longitude: -74.0060)
        let b = Geo.destination(from: a, bearing: 0, meters: 600)
        var sim = MovementSimulator(path: RoutePath([a, b]), profile: TravelMode.walking.profile, seed: 3)
        var top = 0.0
        for _ in 0..<120 { top = max(top, sim.step(dt: 1).speed) }
        #expect(top < 2.0)
        #expect(sim.s > 100)   // it is moving, just slowly
    }
}

@Suite("Real and simulated position")
struct LocationPresentationTests {
    let here = Coordinate(latitude: 40.7128, longitude: -74.0060)
    let there = Coordinate(latitude: 48.8584, longitude: 2.2945)
    let now = Date(timeIntervalSince1970: 1_000_000)

    func fix(_ accuracy: Double = 5, age: TimeInterval = 0) -> RealFix {
        RealFix(coordinate: here, horizontalAccuracy: accuracy, timestamp: now.addingTimeInterval(-age))
    }

    @Test("Before a fix there is nothing to draw")
    func none() {
        let p = LocationPresentation(real: nil, simulated: nil)
        #expect(!p.showsRealMarker && !p.showsSimulatedMarker && !p.realIsLive(now: now))
        #expect(p.title == "Locating you…")
    }

    @Test("Without a simulation the real dot is live and carries its accuracy")
    func realOnly() {
        let p = LocationPresentation(real: fix(8), simulated: nil)
        #expect(p.realIsLive(now: now) && p.showsRealMarker && !p.showsSimulatedMarker)
        #expect(p.accuracyText == "±8 m")
        #expect(!p.realIsCoarse && p.separation == nil)
    }

    @Test("While simulating both markers show, and the real one is no longer live")
    func both() {
        let p = LocationPresentation(real: fix(5, age: 600), simulated: there)
        #expect(p.showsRealMarker && p.showsSimulatedMarker && !p.realIsLive(now: now))
        #expect(p.isSimulating)
        #expect((p.separation ?? 0) > 5_000_000)
        #expect(p.detail(now: now).contains("from your real position"))
        #expect(p.detail(now: now).contains("old"))
        #expect(p.title == "Simulating a location")
    }

    @Test("An old fix is history: not live, and not a trip origin")
    func staleFix() {
        let old = LocationPresentation(real: fix(5, age: 3600), simulated: nil)
        #expect(!old.realIsLive(now: now))
        #expect(LocationPresentation.freshCoordinate(fix(5, age: 3600), now: now) == nil)
        #expect(LocationPresentation.freshCoordinate(fix(5, age: 10), now: now) == here)
        #expect(LocationPresentation.freshCoordinate(nil, now: now) == nil)
    }

    @Test("Coarse and invalid accuracy are reported honestly")
    func accuracy() {
        #expect(LocationPresentation(real: fix(1500), simulated: nil).realIsCoarse)
        #expect(LocationPresentation(real: fix(-1), simulated: nil).accuracyText == nil)
        #expect(LocationPresentation(real: nil, simulated: there).detail(now: now) == Format.coordinate(there))
    }
}

@Suite("Pins and favourite paths")
struct PinTests {
    let a = Coordinate(latitude: 1, longitude: 1)
    let b = Coordinate(latitude: 2, longitude: 2)

    @Test("Pins default to the plain kind and old books still load")
    func legacyBook() throws {
        let old = #"{"items":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Cafe","coordinate":{"latitude":1,"longitude":2},"createdAt":"2026-01-01T00:00:00Z","notes":""}]}"#
        let book = LocationBook.decodeOrEmpty(Data(old.utf8))
        #expect(book.items.count == 1)
        #expect(book.items[0].resolvedKind == .pin)
    }

    @Test("Kinds round-trip and Home is found by kind")
    func kinds() throws {
        var book = LocationBook()
        book.upsert(SavedLocation(name: "Home", coordinate: a, kind: .home))
        book.upsert(SavedLocation(name: "Pier", coordinate: b, kind: .nature))
        let back = LocationBook.decodeOrEmpty(try book.encoded())
        #expect(back.items.map(\.id) == book.items.map(\.id))
        #expect(back.items.map(\.resolvedKind) == [.home, .nature])
        #expect(back.first(of: .home)?.name == "Home")
        #expect(back.first(of: .work) == nil)
        for k in PinKind.allCases { #expect(!k.symbol.isEmpty && !k.title.isEmpty) }
    }

    @Test("Remove by id and nearest-first ordering")
    func removeAndNearest() {
        var book = LocationBook()
        let far = SavedLocation(name: "Far", coordinate: b)
        book.upsert(far)
        book.upsert(SavedLocation(name: "Near", coordinate: a))
        #expect(book.nearest(to: a).map(\.name) == ["Near", "Far"])
        #expect(book.nearest(to: a, limit: 1).count == 1)
        let first = book.remove(id: far.id)
        let second = book.remove(id: far.id)
        #expect(first && !second)
        #expect(book.items.count == 1)
    }

    @Test("A saved path remembers its mode and old files decode without one")
    func pathMode() throws {
        var r = SavedRoute(name: "Loop", origin: a, destination: b, polyline: [a, b],
                           distanceMeters: 10, durationSeconds: 5, mode: LocationMode.fly.rawValue)
        #expect(r.mode == "fly")
        let enc = JSONEncoder()
        let data = try enc.encode(r)
        #expect(try JSONDecoder().decode(SavedRoute.self, from: data).mode == "fly")
        r.mode = nil
        let legacy = try JSONEncoder().encode(r)
        #expect(try JSONDecoder().decode(SavedRoute.self, from: legacy).mode == nil)
    }
}
