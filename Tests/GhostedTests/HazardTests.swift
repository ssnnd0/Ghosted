import Testing
import Foundation
@testable import GhostedCore

@Suite("Hazards: cameras, tolls, timing, import")
struct HazardTests {
    private let overpass = """
    {"version":0.6,"elements":[
      {"type":"node","id":11,"lat":38.9,"lon":-77.0,"tags":{"man_made":"surveillance","surveillance:type":"ALPR","direction":"90"}},
      {"type":"node","id":12,"lat":38.91,"lon":-77.0,"tags":{"highway":"speed_camera"}},
      {"type":"node","id":13,"lat":38.92,"lon":-77.0,"tags":{"enforcement":"traffic_signals"}},
      {"type":"node","id":14,"lat":38.93,"lon":-77.0,"tags":{"barrier":"toll_booth"}},
      {"type":"node","id":15,"lat":38.94,"lon":-77.0,"tags":{"highway":"toll_gantry"}},
      {"type":"node","id":16,"lat":38.95,"lon":-77.0,"tags":{"amenity":"cafe"}},
      {"type":"way","id":17,"tags":{"barrier":"toll_booth"}},
      {"type":"node","id":18,"lat":123,"lon":-77.0,"tags":{"barrier":"toll_booth"}}
    ]}
    """

    @Test("Overpass nodes are classified; other tags, ways and bad points are dropped")
    func parses() throws {
        let records = try HazardOverpass.parse(Data(overpass.utf8))
        #expect(records.map(\.kind) == [.alpr, .speedCamera, .redLightCamera, .tollBooth, .tollBooth])
        #expect(records[0].direction == 90)
        #expect(records[0].node.id == 11 + HazardRecord.idOffset)
    }

    @Test("Garbage from Overpass is a readable error, not a crash")
    func rejectsGarbage() {
        #expect(throws: RouterError.self) { try HazardOverpass.parse(Data("<html>busy</html>".utf8)) }
    }

    @Test("An Overpass runtime remark is a failure, even with partial elements")
    func rejectsRemark() {
        let partial = #"{"elements":[{"type":"node","id":1,"lat":1,"lon":1,"tags":{"barrier":"toll_booth"}}],"remark":"runtime error: Query timed out"}"#
        #expect(throws: RouterError.self) { try HazardOverpass.parse(Data(partial.utf8)) }
    }

    @Test("A capped corridor keeps every road tile, destination included, before any margin")
    func corridorKeepsRoad() {
        let a = Coordinate(latitude: 40.7, longitude: -74)
        let b = Coordinate(latitude: 41.794213, longitude: -77.280313)
        let tiles = HazardTile.corridor(from: a, to: b)
        #expect(tiles.count == 48)
        #expect(tiles.contains(HazardTile(containing: b)))
        #expect(tiles.prefix(19).contains(HazardTile(containing: b)))
    }

    @Test("The query asks for every kind inside the tile")
    func queryCoversKinds() {
        let q = HazardOverpass.query(for: HazardTile(row: 155, col: -309).rect)
        for needle in ["ALPR", "speed_camera", "traffic_signals", "toll_booth", "toll_gantry", "(38.75000,-77.25000,39.00000,-77.00000)"] {
            #expect(q.contains(needle), "missing \(needle)")
        }
        let request = HazardOverpass.request(for: HazardTile(row: 0, col: 0).rect)
        #expect(request.method == .post)
        let body = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
        #expect(body.hasPrefix("data="))
        #expect(!body.dropFirst(5).contains(" "))
    }

    @Test("Tiles line up with their rectangles, including south and west of zero")
    func tiles() {
        let p = Coordinate(latitude: -0.1, longitude: -0.1)
        let tile = HazardTile(containing: p)
        #expect(tile == HazardTile(row: -1, col: -1))
        #expect(tile.rect.contains(lat: p.latitude, lon: p.longitude))
    }

    @Test("A corridor covers the line and neighbours, starts with the road, and respects the cap")
    func corridor() {
        let a = Coordinate(latitude: 38.9, longitude: -77.1)
        let b = Coordinate(latitude: 38.95, longitude: -77.0)
        let tiles = HazardTile.corridor(from: a, to: b)
        #expect(tiles.first == HazardTile(containing: a))
        #expect(tiles.contains(HazardTile(containing: b)))
        let far = HazardTile.corridor(from: a, to: Coordinate(latitude: 34, longitude: -118), limit: 10)
        #expect(far.count == 10)
        #expect(Set(far).count == 10)
    }

    private func route() -> [Coordinate] {
        (0...10).map { Coordinate(latitude: 40 + Double($0) * 0.001, longitude: -74) }
    }

    @Test("Tolls and speed cameras on the route add their delay; ALPRs and far-off points add none")
    func timing() {
        let index = CameraQuadtree()
        index.insert(CameraNode(id: 1, latitude: 40.002, longitude: -74, kind: .tollBooth))
        index.insert(CameraNode(id: 2, latitude: 40.004, longitude: -74, kind: .speedCamera))
        index.insert(CameraNode(id: 3, latitude: 40.006, longitude: -74, kind: .alpr))
        index.insert(CameraNode(id: 4, latitude: 40.008, longitude: -74.01, kind: .tollBooth))   // ~850 m off
        let base = RouteCandidate(polyline: route(), distanceMeters: 1100, durationSeconds: 100)
        let timed = base.applying(hazards: index)
        #expect(timed.durationSeconds == 100 + HazardKind.tollBooth.delaySeconds + HazardKind.speedCamera.delaySeconds)
        #expect(timed.hazardTiming.counts[.tollBooth] == 1)
        #expect(timed.hazardTiming.counts[.alpr] == 1)
        #expect(timed.hazardTiming.summary == "1 speed camera, 1 toll point")
    }

    @Test("No hazards leaves the route untouched")
    func timingNone() {
        let base = RouteCandidate(polyline: route(), distanceMeters: 1100, durationSeconds: 100)
        #expect(base.applying(hazards: CameraQuadtree()).durationSeconds == 100)
    }

    @Test("Filtering keeps only the chosen kinds, and nothing for an empty choice")
    func filtering() {
        let index = CameraQuadtree()
        index.insert(CameraNode(id: 1, latitude: 1, longitude: 1, kind: .alpr))
        index.insert(CameraNode(id: 2, latitude: 2, longitude: 2, kind: .tollBooth))
        #expect(index.filtered(kinds: [.alpr]).count == 1)
        #expect(index.filtered(kinds: []).count == 0)
        #expect(index.count(of: .tollBooth) == 1)
    }

    @Test("A downloaded point next to a same-kind one is a duplicate; a different kind is not")
    func dedupe() {
        let index = CameraQuadtree()
        index.insert(CameraNode(id: 1, latitude: 40, longitude: -74, kind: .alpr))
        #expect(!index.insertUnlessDuplicate(CameraNode(id: 2, latitude: 40.00003, longitude: -74, kind: .alpr)))
        #expect(index.insertUnlessDuplicate(CameraNode(id: 3, latitude: 40.00003, longitude: -74, kind: .speedCamera)))
        #expect(index.count == 2)
    }

    @Test("GeoJSON imports stay ALPR")
    func geojsonKind() throws {
        let json = #"{"features":[{"geometry":{"type":"Point","coordinates":[-74,40]},"properties":{}}]}"#
        let tree = try CameraLoader.loadGeoJSON(data: Data(json.utf8))
        #expect(tree.allCameras().first?.kind == .alpr)
    }

    // MARK: Settings

    @Test("Avoidance choices map to kinds and road classes")
    func settingsMapping() {
        var s = AppSettings()
        #expect(s.avoidedKinds == [.alpr])
        #expect(s.roadAvoidance == .none)
        #expect(s.autoImportHazards)
        s.avoidSpeedCameras = true; s.avoidRedLightCameras = true; s.avoidCameras = false
        s.avoidTolls = true; s.avoidHighways = true
        #expect(s.avoidedKinds == [.speedCamera, .redLightCamera])
        #expect(s.roadAvoidance == RoadAvoidance(tolls: true, highways: true))
    }

    @Test("Settings saved before these options existed still load, with the defaults")
    func oldSettingsLoad() throws {
        let json = #"{"backend":"osrm","avoidCameras":false}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(!s.avoidCameras)
        #expect(!s.avoidTolls && !s.avoidHighways && s.autoImportHazards)
        let round = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(AppSettings(avoidTolls: true)))
        #expect(round.avoidTolls)
    }

    // MARK: Providers

    private let osrmOK = #"{"code":"Ok","routes":[{"distance":1000,"duration":100,"geometry":"_ibE_ibE_ibE_ibE","legs":[]}]}"#

    @Test("OSRM sends exclude for tolls and highways")
    func osrmExclude() async throws {
        let transport = StubTransport(json: osrmOK)
        let provider = OSRMRouteProvider(avoiding: RoadAvoidance(tolls: true, highways: true), transport: transport)
        _ = try? await provider.routes(from: Coordinate(latitude: 0, longitude: 0),
                                       to: Coordinate(latitude: 0.001, longitude: 0.001), via: [], alternatives: false)
        #expect(transport.requests.first?.url.contains("exclude=toll,motorway") == true)
    }

    @Test("OSRM without preferences sends no exclude")
    func osrmNoExclude() async {
        let transport = StubTransport(json: osrmOK)
        _ = try? await OSRMRouteProvider(transport: transport).routes(
            from: Coordinate(latitude: 0, longitude: 0), to: Coordinate(latitude: 0.001, longitude: 0.001),
            via: [], alternatives: false)
        #expect(transport.requests.first?.url.contains("exclude") == false)
    }

    @Test("A server that rejects exclude is asked again without it")
    func osrmFallsBack() async {
        let transport = StubTransport { request in
            request.url.contains("exclude")
                ? HTTPResponse(status: 400, body: Data(#"{"code":"InvalidValue"}"#.utf8))
                : HTTPResponse(status: 200, body: Data(self.osrmOK.utf8))
        }
        let provider = OSRMRouteProvider(avoiding: RoadAvoidance(tolls: true), transport: transport)
        let routes = try? await provider.routes(from: Coordinate(latitude: 0, longitude: 0),
                                                to: Coordinate(latitude: 0.001, longitude: 0.001),
                                                via: [], alternatives: false)
        #expect(routes?.isEmpty == false)
        #expect(transport.requests.count == 2)
    }

    @Test("Valhalla gets use_tolls and use_highways of 0 only for what is avoided")
    func valhallaCosting() async throws {
        let transport = StubTransport(status: 500, body: "{}")
        let provider = ValhallaRouteProvider(baseURL: "https://v.example", avoiding: RoadAvoidance(tolls: true),
                                             transport: transport)
        _ = try? await provider.routes(from: Coordinate(latitude: 0, longitude: 0),
                                       to: Coordinate(latitude: 1, longitude: 1), via: [], alternatives: false)
        let body = try #require(transport.requests.first).jsonBody()
        let auto = ((body["costing_options"] as? [String: Any])?["auto"]) as? [String: Any]
        #expect(auto?["use_tolls"] as? Double == 0)
        #expect(auto?["use_highways"] == nil)
    }

    @Test("GraphHopper downweights toll and motorway roads")
    func graphhopperModel() async throws {
        let transport = StubTransport(status: 500, body: "{}")
        let provider = GraphHopperRouteProvider(avoiding: RoadAvoidance(tolls: true, highways: true), transport: transport)
        _ = try? await provider.routes(from: Coordinate(latitude: 0, longitude: 0),
                                       to: Coordinate(latitude: 1, longitude: 1), via: [], alternatives: true)
        let request = try #require(transport.requests.first)
        #expect(request.bodyString.contains("toll != NO"))
        #expect(request.bodyString.contains("MOTORWAY"))
        #expect(!request.url.contains("alternative_route"))
    }
}

@Suite("Download retry and error wording")
struct DownloadRetryTests {
    /// Answers with each status in turn, then the last one forever.
    private final class Sequenced: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [HTTPResponse]
        private var count = 0
        var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
        init(_ replies: [HTTPResponse]) { self.replies = replies }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { next() }
        private func next() -> HTTPResponse {
            lock.lock(); defer { lock.unlock() }
            count += 1
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
    }

    private let rect = GeoRect(minLat: 38, maxLat: 38.25, minLon: -77, maxLon: -76.75)
    private let ok = HTTPResponse(status: 200, body: Data(#"{"elements":[]}"#.utf8))
    private func busy(_ status: Int) -> HTTPResponse { HTTPResponse(status: status, body: Data("busy".utf8)) }

    @Test("429 and gateway timeouts are retried; a 400 is not")
    func retryable() {
        #expect(DownloadRetry.isRetryable(status: 429))
        #expect(DownloadRetry.isRetryable(status: 504))
        #expect(!DownloadRetry.isRetryable(status: 400))
        #expect(!DownloadRetry.isRetryable(status: 404))
    }

    @Test("A 429 then success returns the data after one pause")
    func recovers() async throws {
        let transport = Sequenced([busy(429), ok])
        let waits = WaitLog()
        let records = try await HazardOverpass.fetch(rect, via: transport) { await waits.add($0) }
        #expect(records.isEmpty)
        #expect(transport.calls == 2)
        #expect(await waits.values == [4])
    }

    @Test("Backoff grows and gives up after the attempt limit")
    func givesUp() async {
        let transport = Sequenced([busy(429)])
        let waits = WaitLog()
        await #expect(throws: RouterError.self) {
            _ = try await HazardOverpass.fetch(rect, via: transport) { await waits.add($0) }
        }
        #expect(transport.calls == 4)
        #expect(await waits.values == [4, 10, 25])
    }

    @Test("A non-retryable error fails at once")
    func noRetryFor400() async {
        let transport = Sequenced([busy(400)])
        await #expect(throws: RouterError.self) {
            _ = try await HazardOverpass.fetch(rect, via: transport) { _ in }
        }
        #expect(transport.calls == 1)
    }

    @Test("A busy server is explained in words, not as raw HTML")
    func friendlyWording() {
        let text = DownloadRetry.friendly(RouterError.http(429, "Overpass returned HTTP 429: <html>..."))
        #expect(text.contains("busy"))
        #expect(!text.contains("<html>"))
    }

    @Test("Long errors shorten to one line and report that they were cut")
    func shortens() {
        let raw = "The loopback tunnel handshake timed out. " + String(repeating: "detail ", count: 40)
        let short = ErrorSummary.short(raw)
        #expect(short == "The loopback tunnel handshake timed out.")
        #expect(ErrorSummary.isTruncated(raw))
        #expect(!ErrorSummary.isTruncated("Short and fine."))
        let noStop = String(repeating: "x", count: 300)
        #expect(ErrorSummary.short(noStop).count == 110)
    }
}

private actor WaitLog {
    private(set) var values: [TimeInterval] = []
    func add(_ v: TimeInterval) { values.append(v) }
}
