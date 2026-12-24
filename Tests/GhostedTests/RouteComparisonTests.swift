import Testing
import Foundation
@testable import GhostedCore

@Suite("Route comparison")
struct RouteComparisonTests {
    let origin = Coordinate(latitude: 40.700, longitude: -74.000)
    let destination = Coordinate(latitude: 40.710, longitude: -74.000)

    /// Straight north: fastest, passes the camera.
    var direct: RouteCandidate {
        RouteCandidate(polyline: [origin, destination], distanceMeters: 1110, durationSeconds: 100)
    }
    /// Jogs ~840 m east: slower, clear of the camera.
    var eastern: RouteCandidate {
        RouteCandidate(polyline: [origin,
                                  Coordinate(latitude: 40.700, longitude: -73.990),
                                  Coordinate(latitude: 40.710, longitude: -73.990),
                                  destination],
                       distanceMeters: 2800, durationSeconds: 160)
    }

    func analyzer(_ cams: [CameraNode]) -> ExposureAnalyzer {
        let index = CameraQuadtree()
        cams.forEach(index.insert)
        return ExposureAnalyzer(index: index, radius: 50)
    }

    let onDirect = CameraNode(id: 1, latitude: 40.705, longitude: -74.000)

    @Test func noIndexGivesOneOption() {
        let options = RouteComparison.options(alternatives: [eastern, direct], avoided: nil,
                                              analyzer: nil, anchors: [origin, destination])
        #expect(options.count == 1)
        #expect(options[0].kind == .fastest)
        #expect(options[0].durationSeconds == 100)
    }

    @Test func balancedPicksFewestCameras() {
        let options = RouteComparison.options(alternatives: [direct, eastern], avoided: nil,
                                              analyzer: analyzer([onDirect]), anchors: [origin, destination])
        #expect(options.map(\.kind) == [.fastest, .balanced, .lowExposure])
        #expect(options[0].cameraCount == 1)
        #expect(options[1].cameraCount == 0)
        #expect(options[1].durationSeconds == 160)
        #expect(options[1].sameAs == nil)
        #expect(options[2].sameAs == .balanced)
    }

    @Test func sameRouteIsMarked() {
        let options = RouteComparison.options(alternatives: [direct], avoided: nil,
                                              analyzer: analyzer([]), anchors: [origin, destination])
        #expect(options.count == 3)
        #expect(options[1].sameAs == .fastest)
        #expect(options[2].sameAs == .fastest)
    }

    @Test func avoidedRouteWinsPrivateWhenCleaner() {
        let detour = RouteCandidate(polyline: eastern.polyline, distanceMeters: 2800, durationSeconds: 170)
        let options = RouteComparison.options(alternatives: [direct],
                                              avoided: (detour, [Coordinate(latitude: 40.705, longitude: -73.990)]),
                                              analyzer: analyzer([onDirect]), anchors: [origin, destination])
        #expect(options[1].sameAs == .fastest)          // only one alternative
        #expect(options[2].cameraCount == 0)
        #expect(options[2].vias.count == 1)
        #expect(options[2].sameAs == nil)
    }

    @Test func camerasAtTheAnchorsAreIgnored() {
        let atOrigin = CameraNode(id: 2, latitude: 40.7001, longitude: -74.000)
        let options = RouteComparison.options(alternatives: [direct], avoided: nil,
                                              analyzer: analyzer([atOrigin]), anchors: [origin, destination])
        #expect(options[0].cameraCount == 0)
    }

    @Test func emptyInputGivesNothing() {
        #expect(RouteComparison.options(alternatives: [], avoided: nil, analyzer: nil, anchors: []).isEmpty)
    }

    @Test func timeCostTextRoundsAndHidesTinyDifferences() {
        func route(_ seconds: Double) -> ScoredRoute {
            ScoredRoute(kind: .fastest,
                        candidate: RouteCandidate(polyline: [origin, destination], distanceMeters: 1000,
                                                  durationSeconds: seconds),
                        hits: [])
        }
        #expect(route(100 + 240).timeCostText(versus: route(100)) == "+4 min")
        #expect(route(130).timeCostText(versus: route(100)) == nil)
        #expect(route(100).timeCostText(versus: route(200)) == nil)
        #expect(route(100 + 3600).timeCostText(versus: route(100)) == "+1 h")
        #expect(route(100 + 5400).timeCostText(versus: route(100)) == "+1 h 30 min")
    }
}
