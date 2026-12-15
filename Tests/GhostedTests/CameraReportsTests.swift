import Testing
import Foundation
@testable import GhostedCore

@Suite("Camera reports")
struct CameraReportsTests {
    let here = Coordinate(latitude: 40.7, longitude: -74.0)

    @Test("A report gets a negative id and merges into the index")
    func addAndMerge() throws {
        var reports = CameraReports()
        let r = try reports.add(at: here, direction: -90, note: "  corner pole  ")
        #expect(r.id < 0)
        #expect(r.direction == 270)
        #expect(r.note == "corner pole")
        let index = CameraQuadtree()
        reports.merge(into: index)
        #expect(index.count == 1)
    }

    @Test("Ids stay unique and never clash")
    func ids() throws {
        var reports = CameraReports()
        let a = try reports.add(at: here)
        let b = try reports.add(at: Geo.destination(from: here, bearing: 0, meters: 100))
        #expect(a.id != b.id)
    }

    @Test("A spot next to an existing camera or report is a duplicate")
    func duplicates() throws {
        let index = CameraQuadtree()
        index.insert(CameraNode(id: 5, latitude: here.latitude, longitude: here.longitude))
        var reports = CameraReports()
        #expect(throws: CameraReports.AddError.duplicate) {
            try reports.add(at: Geo.destination(from: here, bearing: 0, meters: 5), existing: index)
        }
        try reports.add(at: Geo.destination(from: here, bearing: 0, meters: 200), existing: index)
        #expect(throws: CameraReports.AddError.duplicate) {
            try reports.add(at: Geo.destination(from: here, bearing: 0, meters: 205))
        }
    }

    @Test("Invalid coordinates are refused")
    func invalid() {
        var reports = CameraReports()
        #expect(throws: CameraReports.AddError.invalidCoordinate) {
            try reports.add(at: Coordinate(latitude: 91, longitude: 0))
        }
        #expect(throws: CameraReports.AddError.invalidCoordinate) {
            try reports.add(at: Coordinate(latitude: .nan, longitude: 0))
        }
    }

    @Test("Round trip, removal, and a damaged file reads as empty")
    func persistence() throws {
        var reports = CameraReports()
        let r = try reports.add(at: here, note: "x")
        let back = CameraReports.decode(try reports.encoded())
        #expect(back.items.count == 1)
        #expect(back.items.first?.note == "x")
        reports.remove(id: r.id)
        #expect(reports.items.isEmpty)
        #expect(CameraReports.decode(Data("nope".utf8)).items.isEmpty)
    }
}
