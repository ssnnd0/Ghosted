import Testing
import Foundation
@testable import GhostedCore

@Suite("Recent places")
struct RecentPlacesTests {
    let a = Coordinate(latitude: 40.7128, longitude: -74.0060)
    let b = Coordinate(latitude: 40.7580, longitude: -73.9855)

    @Test func newestFirstAndCapped() {
        var recents = RecentPlaces()
        for i in 0..<12 {
            recents.record(name: "Place \(i)", coordinate: Coordinate(latitude: 40 + Double(i) * 0.01, longitude: -74))
        }
        #expect(recents.items.count == RecentPlaces.maxItems)
        #expect(recents.items.first?.name == "Place 11")
    }

    @Test func sameSpotMovesToFrontWithNewName() {
        var recents = RecentPlaces()
        recents.record(name: "Home", coordinate: a)
        recents.record(name: "Work", coordinate: b)
        recents.record(name: "Home again", coordinate: Coordinate(latitude: a.latitude + 0.0001, longitude: a.longitude))
        #expect(recents.items.map(\.name) == ["Home again", "Work"])
    }

    @Test func blankAndCoordinateNamesAreSkipped() {
        var recents = RecentPlaces()
        recents.record(name: "   ", coordinate: a)
        recents.record(name: "40.71280, -74.00600", coordinate: a)
        #expect(recents.items.isEmpty)
    }

    @Test func roundTripsAndToleratesGarbage() throws {
        var recents = RecentPlaces()
        recents.record(name: "Cafe", coordinate: a)
        let data = try JSONEncoder().encode(recents)
        #expect(RecentPlaces.decodeOrEmpty(data) == recents)
        #expect(RecentPlaces.decodeOrEmpty(Data("nope".utf8)).items.isEmpty)
    }
}
