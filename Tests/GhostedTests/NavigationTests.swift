import Testing
import Foundation
@testable import GhostedCore

@Suite("Turn-by-turn navigation")
struct NavigationTests {
    // A straight road north (lat increases) of ~2.2 km, with a turn at ~1.1 km.
    let a = Coordinate(latitude: 40.000, longitude: -74.000)
    let b = Coordinate(latitude: 40.010, longitude: -74.000)
    let c = Coordinate(latitude: 40.010, longitude: -73.990)

    func route(steps: [RouteStep]) -> RouteCandidate {
        let line = StraightLine.polyline(from: a, to: b) + StraightLine.polyline(from: b, to: c).dropFirst()
        let length = RoutePath(line).length
        return RouteCandidate(polyline: line, distanceMeters: length, durationSeconds: 200, steps: steps)
    }

    var turnSteps: [RouteStep] {
        [RouteStep(kind: .depart, streetName: "Start St", location: a),
         RouteStep(kind: .turn, direction: .right, streetName: "Main St", location: b),
         RouteStep(kind: .arrive, location: c)]
    }

    // MARK: Instructions

    @Test func instructionText() {
        let turn = RouteStep(kind: .turn, direction: .left, streetName: "Elm St", location: a)
        #expect(turn.instruction == "Turn left onto Elm St")
        #expect(RouteStep(kind: .turn, direction: .slightRight, location: a).instruction == "Bear right")
        #expect(RouteStep(kind: .roundabout, streetName: "A1", location: a, exit: 2).instruction
                == "At the roundabout, take the 2nd exit onto A1")
        #expect(RouteStep(kind: .arrive, direction: .left, location: a).instruction
                == "Arrive at your destination, on the left")
        #expect(RouteStep(kind: .uturn, direction: .uturn, location: a).instruction == "Make a U-turn")
        #expect(turn.symbolName == "arrow.turn.up.left")
    }

    // MARK: Guide

    @Test func announcesNextTurnAndDistance() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        let state = guide.update(position: a)
        #expect(state.next?.kind == .turn)
        #expect(state.following?.kind == .arrive)
        let toTurn = Geo.haversine(a, b)
        #expect(abs(state.distanceToNextMeters - toTurn) < 30)
        #expect(!state.isOffRoute)
        #expect(!state.hasArrived)
    }

    @Test func advancesPastTakenManeuver() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        _ = guide.update(position: a)
        let past = Coordinate(latitude: 40.010, longitude: -73.995)
        let state = guide.update(position: past)
        #expect(state.next?.kind == .arrive)
        #expect(state.remainingMeters > 300 && state.remainingMeters < 600)
    }

    @Test func farFromDestinationIsNotArrival() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        // ~450 m south-east of the end, but projecting onto the last segment's end.
        let wide = Coordinate(latitude: 40.0145, longitude: -73.990)
        #expect(!guide.update(position: wide).hasArrived)
    }

    @Test func arrives() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        let state = guide.update(position: c)
        #expect(state.hasArrived)
    }

    @Test func promptsFireOncePerStage() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        // ~600 m before the turn: only the far stage is due.
        let far = Coordinate(latitude: 40.0045, longitude: -74.000)
        let p1 = guide.update(position: far).prompt
        #expect(p1?.stage == .far)
        #expect(guide.update(position: far).prompt == nil)
        // ~150 m: near. ~20 m: now.
        #expect(guide.update(position: Coordinate(latitude: 40.0086, longitude: -74.000)).prompt?.stage == .near)
        #expect(guide.update(position: Coordinate(latitude: 40.0098, longitude: -74.000)).prompt?.stage == .now)
        #expect(guide.update(position: Coordinate(latitude: 40.0099, longitude: -74.000)).prompt == nil)
    }

    @Test func offRouteNeedsThreeFixes() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        let off = Coordinate(latitude: 40.005, longitude: -74.003)    // ~250 m west of the road
        #expect(!guide.update(position: off).isOffRoute)
        #expect(!guide.update(position: off).isOffRoute)
        #expect(guide.update(position: off).isOffRoute)
        // Back on the road clears it.
        #expect(!guide.update(position: Coordinate(latitude: 40.005, longitude: -74.000)).isOffRoute)
    }

    @Test func noStepsMeansNoManeuvers() {
        var guide = NavigationGuide(route: route(steps: []))
        let state = guide.update(position: a)
        #expect(state.next == nil)
        #expect(!guide.hasSteps)
        #expect(state.remainingMeters > 1900)
    }

    @Test func remainingTimeScalesWithDistance() {
        var guide = NavigationGuide(route: route(steps: turnSteps))
        let atStart = guide.update(position: a)
        let atTurn = guide.update(position: b)
        let nearEnd = guide.update(position: Coordinate(latitude: 40.010, longitude: -73.9955))
        #expect(atStart.remainingSeconds > 190 && atStart.remainingSeconds <= 200)
        #expect(atTurn.remainingSeconds > 80 && atTurn.remainingSeconds < 120)
        #expect(nearEnd.remainingSeconds < atTurn.remainingSeconds)
        // Proportional to the distance left.
        #expect(abs(atTurn.remainingSeconds / atStart.remainingSeconds
                    - atTurn.remainingMeters / atStart.remainingMeters) < 0.01)
    }

    // MARK: Providers

    @Test func osrmParsesStepsAndDropsViaArrivals() async throws {
        let line = Geo.encodePolyline([a, b, c], precision: .p1e6)
        let json = """
        {"code":"Ok","routes":[{"distance":2000,"duration":200,"geometry":"\(line)","legs":[
          {"steps":[
            {"name":"Start St","maneuver":{"location":[-74.0,40.0],"type":"depart","modifier":"north"}},
            {"name":"","maneuver":{"location":[-74.0,40.005],"type":"arrive","modifier":"straight"}}]},
          {"steps":[
            {"name":"Start St","maneuver":{"location":[-74.0,40.005],"type":"depart"}},
            {"name":"Main St","maneuver":{"location":[-74.0,40.01],"type":"turn","modifier":"right"}},
            {"name":"","maneuver":{"location":[-73.99,40.01],"type":"arrive"}}]}]}]}
        """
        let transport = StubTransport(json: json)
        let provider = OSRMRouteProvider(transport: transport)
        let routes = try await provider.routes(from: a, to: c, via: [], alternatives: false)
        let steps = routes[0].steps
        #expect(transport.requests[0].url.contains("steps=true"))
        #expect(steps.map(\.kind) == [.depart, .turn, .arrive])
        #expect(steps[1].direction == .right)
        #expect(steps[1].streetName == "Main St")
        #expect(abs(steps[1].location.latitude - 40.01) < 1e-9)
    }

    @Test func osrmSkipsRoundaboutExitNotes() async throws {
        let line = Geo.encodePolyline([a, b], precision: .p1e6)
        let json = """
        {"code":"Ok","routes":[{"distance":10,"duration":1,"geometry":"\(line)","legs":[{"steps":[
          {"name":"Ring","maneuver":{"location":[-74.0,40.0],"type":"roundabout","modifier":"right","exit":3}},
          {"name":"Ring","maneuver":{"location":[-74.0,40.001],"type":"exit roundabout","modifier":"right","exit":3}},
          {"name":"","maneuver":{"location":[-74.0,40.01],"type":"arrive"}}]}]}]}
        """
        let routes = try await OSRMRouteProvider(transport: StubTransport(json: json))
            .routes(from: a, to: b, via: [], alternatives: false)
        #expect(routes[0].steps.map(\.kind) == [.roundabout, .arrive])
        #expect(routes[0].steps[0].exit == 3)
    }

    @Test func valhallaParsesManeuvers() async throws {
        let shape = Geo.encodePolyline([a, b, c], precision: .p1e6)
        let json = """
        {"trip":{"status":0,"summary":{"length":2.0,"time":200},"legs":[{"shape":"\(shape)","maneuvers":[
          {"type":1,"street_names":["Start St"],"begin_shape_index":0},
          {"type":10,"street_names":["Main St"],"begin_shape_index":1},
          {"type":4,"begin_shape_index":2}]}]}}
        """
        let routes = try await ValhallaRouteProvider(baseURL: "https://v.example", transport: StubTransport(json: json))
            .routes(from: a, to: c, via: [], alternatives: false)
        let steps = routes[0].steps
        #expect(steps.map(\.kind) == [.depart, .turn, .arrive])
        #expect(steps[1].direction == .right)
        #expect(abs(steps[1].location.latitude - 40.01) < 1e-6)
    }

    @Test func graphHopperParsesInstructions() async throws {
        let json = """
        {"paths":[{"distance":2000,"time":200000,
          "points":{"coordinates":[[-74.0,40.0],[-74.0,40.01],[-73.99,40.01]]},
          "instructions":[
            {"sign":0,"street_name":"Start St","interval":[0,1]},
            {"sign":2,"street_name":"Main St","interval":[1,2]},
            {"sign":4,"street_name":"","interval":[2,2]}]}]}
        """
        let routes = try await GraphHopperRouteProvider(transport: StubTransport(json: json))
            .routes(from: a, to: c, via: [], alternatives: false)
        let steps = routes[0].steps
        #expect(steps.map(\.kind) == [.continueStraight, .turn, .arrive])
        #expect(steps[1].direction == .right)
    }

    @Test func pacingKeepsSteps() {
        let r = route(steps: turnSteps)
        #expect(r.paced(for: .walking).steps == r.steps)
    }

    @Test func spokenText() {
        let turn = RouteStep(kind: .turn, direction: .left, streetName: "Elm St", location: a)
        #expect(NavigationSpeech.distance(310) == "300 metres")
        #expect(NavigationSpeech.distance(20) == "50 metres")
        #expect(NavigationSpeech.distance(980) == "1 kilometre")
        #expect(NavigationSpeech.distance(1500) == "1.5 kilometres")
        #expect(NavigationSpeech.distance(90, imperial: true) == "300 feet")
        #expect(NavigationSpeech.distance(800, imperial: true) == "0.5 miles")
        #expect(NavigationSpeech.distance(1609, imperial: true) == "1 mile")
        #expect(NavigationSpeech.distance(2414, imperial: true) == "1.5 miles")
        #expect(NavigationSpeech.text(for: GuidancePrompt(stepIndex: 0, stage: .near, distanceMeters: 240), step: turn)
                == "In 250 metres, turn left onto Elm St")
        #expect(NavigationSpeech.text(for: GuidancePrompt(stepIndex: 0, stage: .now, distanceMeters: 20), step: turn)
                == "Turn left onto Elm St")
    }
}
