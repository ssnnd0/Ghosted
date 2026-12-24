import Testing
import Foundation
@testable import GhostedCore

@Suite("GPX")
struct GPXTests {
    let pts = [Coordinate(latitude: 40.7128, longitude: -74.0060),
               Coordinate(latitude: 40.7580, longitude: -73.9855)]

    @Test("Export then parse round-trips to 6 decimals")
    func roundTrip() throws {
        let parsed = try GPX.parse(GPX.export(name: "Midtown", points: pts))
        #expect(parsed.count == 2)
        #expect(abs(parsed[0].latitude - 40.7128) < 1e-6)
        #expect(abs(parsed[1].longitude - -73.9855) < 1e-6)
    }

    @Test("Names are XML-escaped")
    func escaping() {
        let xml = GPX.export(name: "A & B <c>", points: pts)
        #expect(xml.contains("A &amp; B &lt;c&gt;"))
    }

    @Test("Accepts single quotes and route points")
    func singleQuotesAndRoutePoints() throws {
        let xml = "<gpx><rte><rtept lat='10.5' lon='20.25'><ele>3</ele></rtept></rte></gpx>"
        let parsed = try GPX.parse(xml)
        #expect(parsed == [Coordinate(latitude: 10.5, longitude: 20.25)])
    }

    @Test("Track points win over waypoints")
    func trackWins() throws {
        let xml = "<gpx><wpt lat=\"1\" lon=\"1\"/><trk><trkseg><trkpt lat=\"2\" lon=\"2\"/></trkseg></trk></gpx>"
        #expect(try GPX.parse(xml) == [Coordinate(latitude: 2, longitude: 2)])
    }

    @Test("Out-of-range and missing attributes are rejected with the point number")
    func invalid() {
        #expect(throws: GPXError.invalidPoint(index: 0)) {
            try GPX.parse("<gpx><trkpt lat=\"91\" lon=\"0\"/></gpx>")
        }
        #expect(throws: GPXError.invalidPoint(index: 1)) {
            try GPX.parse("<gpx><trkpt lat=\"1\" lon=\"1\"/><trkpt lat=\"2\"/></gpx>")
        }
    }

    @Test("A file with no points says so")
    func empty() {
        #expect(throws: GPXError.noPoints) { try GPX.parse("<gpx></gpx>") }
    }

    @Test("Similar tag names are not points")
    func lookalikeTags() {
        #expect(throws: GPXError.noPoints) { try GPX.parse("<gpx><trkptx lat=\"1\" lon=\"1\"/></gpx>") }
    }
}

@Suite("Joystick")
struct JoystickTests {
    let start = Coordinate(latitude: 40, longitude: -75)

    @Test("Full deflection north for 1 s moves one walking-speed step")
    func movesNorth() {
        var j = Joystick(start: start, mode: .walking)
        j.steer(toward: 0, deflection: 1)
        let p = j.step(dt: 1)
        #expect(abs(Geo.haversine(start, p) - TravelMode.walking.speed) < 0.05)
        #expect(p.latitude > start.latitude)
    }

    @Test("Centred stick does not move")
    func centred() {
        var j = Joystick(start: start)
        j.steer(toward: 90, deflection: 0)
        #expect(j.step(dt: 1) == start)
    }

    @Test("Long gaps are clamped so they can't become a jump")
    func clampsStep() {
        var j = Joystick(start: start, mode: .driving)
        j.steer(toward: 90, deflection: 1)
        let p = j.step(dt: 600)
        #expect(Geo.haversine(start, p) <= TravelMode.driving.speed * Joystick.maxStep + 0.1)
    }

    @Test("Bad input is ignored and headings wrap")
    func sanitises() {
        var j = Joystick(start: start, heading: -90)
        #expect(j.heading == 270)
        j.steer(toward: .nan, deflection: 1)
        #expect(j.heading == 270)
        j.steer(toward: 450, deflection: 5)
        #expect(j.heading == 90)
        #expect(j.step(dt: .infinity) == start)
    }

    @Test("Modes are ordered by speed and each has a matching profile")
    func modes() {
        let speeds = TravelMode.allCases.map(\.speed)
        #expect(speeds == speeds.sorted())
        for m in TravelMode.allCases { #expect(m.profile.cruiseSpeed > 0) }
        #expect(TravelMode.walking.profile.cruiseSpeed == TravelMode.walking.speed)
    }

    @Test("Teleport keeps heading and stops motion")
    func teleport() {
        var j = Joystick(start: start)
        j.steer(toward: 45, deflection: 1)
        let dest = Coordinate(latitude: 1, longitude: 1)
        j.teleport(to: dest)
        #expect(j.position == dest)
        #expect(j.heading == 45)
        #expect(j.step(dt: 1) == dest)
    }
}

@Suite("LocationBook")
struct LocationBookTests {
    @Test("Upsert replaces by name, case-insensitively, keeping id and date")
    func upsert() {
        var book = LocationBook()
        let original = SavedLocation(name: "Home", coordinate: Coordinate(latitude: 1, longitude: 1),
                                     createdAt: Date(timeIntervalSince1970: 100))
        book.upsert(original)
        book.upsert(SavedLocation(name: " home ", coordinate: Coordinate(latitude: 2, longitude: 2)))
        #expect(book.items.count == 1)
        #expect(book.items[0].id == original.id)
        #expect(book.items[0].createdAt == original.createdAt)
        #expect(book.items[0].coordinate.latitude == 2)
    }

    @Test("Remove reports whether anything was removed")
    func remove() {
        var book = LocationBook(items: [SavedLocation(name: "A", coordinate: Coordinate(latitude: 0, longitude: 0))])
        // `remove` mutates, so call it outside the macro (#expect captures its operands immutably).
        let removed = book.remove(named: "a")
        let removedAgain = book.remove(named: "a")
        #expect(removed)
        #expect(!removedAgain)
    }

    @Test("Encodes and decodes; garbage gives an empty book")
    func persistence() throws {
        let book = LocationBook(items: [SavedLocation(name: "Pool", coordinate: Coordinate(latitude: 38.9, longitude: -77.1),
                                                      createdAt: Date(timeIntervalSince1970: 1_700_000_000))])
        #expect(LocationBook.decodeOrEmpty(try book.encoded()) == book)
        #expect(LocationBook.decodeOrEmpty(Data("not json".utf8)).items.isEmpty)
    }
}

@Suite("Joystick pad reading")
struct JoystickReadingTests {
    @Test("Up is north, right is east, down is south, left is west")
    func compass() throws {
        let up = try #require(Joystick.reading(dx: 0, dy: -50, radius: 50))
        let right = try #require(Joystick.reading(dx: 50, dy: 0, radius: 50))
        let down = try #require(Joystick.reading(dx: 0, dy: 50, radius: 50))
        let left = try #require(Joystick.reading(dx: -50, dy: 0, radius: 50))
        #expect(abs(up.bearing - 0) < 0.001)
        #expect(abs(right.bearing - 90) < 0.001)
        #expect(abs(down.bearing - 180) < 0.001)
        #expect(abs(left.bearing - 270) < 0.001)
        #expect(up.deflection == 1)
    }

    @Test("Inside the dead zone reads as centred")
    func deadZone() throws {
        let r = try #require(Joystick.reading(dx: 2, dy: 2, radius: 50))
        #expect(r.deflection == 0)
    }

    @Test("Past the rim stays at full deflection")
    func clamped() throws {
        let r = try #require(Joystick.reading(dx: 500, dy: 0, radius: 50))
        #expect(r.deflection == 1)
    }

    @Test("Bad input is rejected")
    func invalid() {
        #expect(Joystick.reading(dx: .nan, dy: 0, radius: 50) == nil)
        #expect(Joystick.reading(dx: 1, dy: 1, radius: 0) == nil)
    }
}

@Suite("Speed formatting")
struct SpeedFormatTests {
    @Test func convertsToKmhAndMph() {
        #expect(Format.speed(10, mph: false) == (36, "km/h"))
        #expect(Format.speed(10, mph: true) == (22, "mph"))
    }
    @Test func invalidSpeedsReadAsZero() {
        #expect(Format.speed(-1, mph: false).value == 0)
        #expect(Format.speed(.nan, mph: true).value == 0)
    }
    @Test func mphRegions() {
        #expect(Format.usesMilesPerHour(regionCode: "us"))
        #expect(Format.usesMilesPerHour(regionCode: "GB"))
        #expect(!Format.usesMilesPerHour(regionCode: "GE"))
        #expect(!Format.usesMilesPerHour(regionCode: nil))
    }
}

@Suite("Trip stats")
struct TripStatsTests {
    @Test func tracksTopAndAverageOfMovingSamples() {
        var stats = TripStats()
        [0, 10, 20, 0.1, .nan, -5].forEach { stats.record(speed: $0) }
        #expect(stats.topSpeed == 20)
        #expect(stats.averageSpeed == 15)
        #expect(stats.hasData)
    }
    @Test func emptyTripHasNoData() {
        let stats = TripStats()
        #expect(stats.averageSpeed == 0)
        #expect(!stats.hasData)
    }
}

@Suite("Imperial distances")
struct ImperialDistanceTests {
    @Test func feetThenMiles() {
        #expect(Format.distance(100, imperial: true) == "330 ft")
        #expect(Format.distance(1609.344, imperial: true) == "1.0 mi")
        #expect(Format.distance(20_000, imperial: true) == "12 mi")
    }
    @Test func metricUnchanged() {
        #expect(Format.distance(1500, imperial: false) == Format.distance(1500))
    }
}
