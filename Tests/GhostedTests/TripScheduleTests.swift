import Testing
import Foundation
@testable import GhostedCore

@Suite("Trip schedule")
struct TripScheduleTests {
    let here = Coordinate(latitude: 40.7, longitude: -74.0)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Trips are kept in start order")
    func ordering() throws {
        var s = TripSchedule()
        try s.add(name: "b", mode: .walk, destination: here, at: now + 600, now: now)
        try s.add(name: "a", mode: .drive, destination: here, at: now + 60, now: now)
        #expect(s.items.map(\.name) == ["a", "b"])
    }

    @Test("Past times, bad places and a full list are refused")
    func refusals() throws {
        var s = TripSchedule()
        #expect(throws: TripSchedule.ScheduleError.inPast) {
            try s.add(name: "x", mode: .walk, destination: here, at: now - 1, now: now)
        }
        #expect(throws: TripSchedule.ScheduleError.invalidDestination) {
            try s.add(name: "x", mode: .walk, destination: Coordinate(latitude: 200, longitude: 0),
                      at: now + 5, now: now)
        }
        for i in 0..<TripSchedule.maxItems {
            try s.add(name: "t\(i)", mode: .fly, destination: here, at: now + 10 + Double(i), now: now)
        }
        #expect(throws: TripSchedule.ScheduleError.tooMany) {
            try s.add(name: "x", mode: .walk, destination: here, at: now + 999, now: now)
        }
    }

    @Test("take returns due trips, drops missed ones and keeps the future")
    func take() throws {
        var s = TripSchedule()
        try s.add(name: "missed", mode: .walk, destination: here, at: now + 10, now: now)
        try s.add(name: "due", mode: .walk, destination: here, at: now + 1000, now: now)
        try s.add(name: "later", mode: .walk, destination: here, at: now + 5000, now: now)
        let at = now + 1000 + 60
        let result = s.take(now: at)
        #expect(result.due.map(\.name) == ["due"])
        #expect(result.missed.map(\.name) == ["missed"])
        #expect(s.items.map(\.name) == ["later"])
        #expect(s.take(now: at).due.isEmpty)
    }

    @Test("Empty names get a default and long names are cut")
    func names() throws {
        var s = TripSchedule()
        let a = try s.add(name: "   ", mode: .walk, destination: here, at: now + 5, now: now)
        let b = try s.add(name: String(repeating: "z", count: 200), mode: .walk, destination: here,
                          at: now + 6, now: now)
        #expect(a.name == "Scheduled trip")
        #expect(b.name.count == TripSchedule.maxNameLength)
    }

    @Test("Round trip and damaged data")
    func persistence() throws {
        var s = TripSchedule()
        try s.add(name: "a", mode: .drive, destination: here, at: now + 5, now: now)
        let back = TripSchedule.decodeOrEmpty(try s.encoded())
        #expect(back.items.count == 1)
        #expect(TripSchedule.decodeOrEmpty(Data("{".utf8)).items.isEmpty)
    }
}
