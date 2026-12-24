// CarPlay navigation. iOS-only.
//
// CarPlay only shows a navigation app that Apple has approved for the
// `com.apple.developer.carplay-maps` entitlement. A free Apple ID (Sideloadly, AltStore) cannot
// obtain it, so on such a build this scene is simply never connected and the code is inert.
// See docs/CARPLAY.md.

#if os(iOS)
import CarPlay
import MapKit
import UIKit
import GhostedCore

/// Entry point for the car display. Declared in Info.plist under
/// `CPTemplateApplicationSceneSessionRoleApplication`.
@objc(GhostedCarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var navigator: CarPlayNavigator?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow) {
        let map = CarMapViewController()
        window.rootViewController = map
        let navigator = CarPlayNavigator(model: AppModel.shared, interface: interfaceController, map: map)
        self.navigator = navigator
        navigator.start()
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        navigator?.stop()
        navigator = nil
    }
}

/// The map drawn on the car's screen, under CarPlay's own buttons and guidance panel.
@MainActor
final class CarMapViewController: UIViewController, MKMapViewDelegate {
    private let map = MKMapView()
    private var overlay: MKOverlay?

    init() { super.init(nibName: nil, bundle: nil) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        map.translatesAutoresizingMaskIntoConstraints = false
        map.delegate = self
        MapStyle.configure(map, driving: true, traffic: AppModel.shared.showsTraffic)
        view.addSubview(map)
        NSLayoutConstraint.activate([
            map.topAnchor.constraint(equalTo: view.topAnchor),
            map.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            map.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    func follow(_ coordinate: Coordinate, heading: Double) {
        map.camera = MKMapCamera(lookingAtCenter: coordinate.cl, fromDistance: 900, pitch: 50, heading: heading)
    }

    func show(route polyline: [Coordinate]?) {
        if let overlay { map.removeOverlay(overlay) }
        overlay = nil
        guard let polyline, polyline.count > 1 else { return }
        let line = MapStyle.line(polyline, tag: "drive")
        overlay = line
        map.addOverlay(line, level: .aboveRoads)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        MapStyle.renderer(for: overlay, selectedTag: "drive")
    }
}

/// Drives the CarPlay templates: pick a place, preview routes, then guide turn by turn.
///
/// Position comes from `AppModel.currentOrigin`, so it follows the real GPS normally and the
/// simulated position while Ghosted is spoofing, exactly as the phone's own screens do.
@MainActor
final class CarPlayNavigator: NSObject, CPMapTemplateDelegate, CPSearchTemplateDelegate {
    private let model: AppModel
    private let interface: CPInterfaceController
    private let map: CarMapViewController
    private let template = CPMapTemplate()
    private let voice = NavigationVoice()

    private var trip: CPTrip?
    private var session: CPNavigationSession?
    private var guide: NavigationGuide?
    private var route: RouteCandidate?
    private var lastIndex: Int?
    private var lastPosition: Coordinate?
    private var rerouting = false
    private var lastRerouteAt = Date.distantPast
    private var planTask: Task<Void, Never>?
    /// Identifies the trip in progress, so a reroute or search that finishes late is dropped.
    private var tripToken = UUID()
    private var searchToken = 0
    private var refreshManeuvers = true

    init(model: AppModel, interface: CPInterfaceController, map: CarMapViewController) {
        self.model = model
        self.interface = interface
        self.map = map
        super.init()
    }

    func start() {
        template.mapDelegate = self
        template.leadingNavigationBarButtons = [
            CPBarButton(title: "Places") { [weak self] _ in self?.showPlaces() },
        ]
        template.trailingNavigationBarButtons = [
            CPBarButton(title: "Search") { [weak self] _ in self?.showSearch() },
        ]
        interface.setRootTemplate(template, animated: false, completion: nil)
        model.real.start()
        model.real.setNavigating(true)
        model.observeLocation(self) { [weak self] in self?.positionChanged() }
        positionChanged()
    }

    func stop() {
        planTask?.cancel()
        voice.stop()
        model.real.setNavigating(false)
        if model.navigationOwner === self { model.navigationOwner = nil }
        tripToken = UUID()
        session?.cancelTrip()
        session = nil
        guide = nil
    }

    // MARK: Choosing a destination

    private func showPlaces() {
        let items = model.places.items.map { place -> CPListItem in
            let item = CPListItem(text: place.name, detailText: (place.kind?.title ?? "Place"))
            item.handler = { [weak self] _, completion in
                self?.interface.popToRootTemplate(animated: true, completion: nil)
                self?.plan(to: place.coordinate, name: place.name)
                completion()
            }
            return item
        }
        let list = CPListTemplate(title: "Saved places", sections: [CPListSection(items: items)])
        interface.pushTemplate(list, animated: true, completion: nil)
    }

    private func showSearch() {
        let search = CPSearchTemplate()
        search.delegate = self
        interface.pushTemplate(search, animated: true, completion: nil)
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void) {
        guard searchText.count >= 3 else { completionHandler([]); return }
        // CarPlay hands over a plain closure; it is called back on the main actor below.
        nonisolated(unsafe) let done = completionHandler
        searchToken += 1
        let mine = searchToken
        Task { @MainActor in
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = searchText
            let response = try? await MKLocalSearch(request: request).start()
            // A slower, older query must not replace the results for the current one.
            guard mine == self.searchToken else { return }
            let found = (response?.mapItems ?? []).prefix(8).map { item -> CPListItem in
                let row = CPListItem(text: item.name ?? "Place", detailText: item.placemark.title ?? "")
                row.userInfo = item
                return row
            }
            done(Array(found))
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        completionHandler()
        guard let mapItem = item.userInfo as? MKMapItem else { return }
        interface.popToRootTemplate(animated: true, completion: nil)
        let c = mapItem.placemark.coordinate
        plan(to: Coordinate(latitude: c.latitude, longitude: c.longitude), name: mapItem.name ?? "Destination")
    }

    // MARK: Planning

    private func plan(to destination: Coordinate, name: String) {
        planTask?.cancel()
        // Plan from a live position, never a stored or default one.
        guard let origin = model.guidanceFix else {
            template.showTripPreviews([], textConfiguration: nil)
            return
        }
        planTask = Task { [weak self] in
            guard let self else { return }
            let result = try? await self.model.session.planner.compare(from: origin, to: destination)
            // A newer request owns the previews now; leave them alone.
            if Task.isCancelled { return }
            guard let options = result, !options.isEmpty else {
                self.template.showTripPreviews([], textConfiguration: nil)
                return
            }
            let choices = options.map { option -> CPRouteChoice in
                let summary = "\(option.kind.title) · \(Format.duration(option.durationSeconds))"
                let cameras = Format.count(option.cameraCount, "camera")
                let choice = CPRouteChoice(summaryVariants: [summary],
                                           additionalInformationVariants: ["\(Format.local(option.distanceMeters)) · \(cameras)"],
                                           selectionSummaryVariants: [summary])
                choice.userInfo = option
                return choice
            }
            let trip = CPTrip(origin: MKMapItem.forCurrentLocation(),
                              destination: Self.mapItem(destination, name: name),
                              routeChoices: choices)
            self.template.showTripPreviews([trip], textConfiguration: nil)
        }
    }

    private static func mapItem(_ c: Coordinate, name: String) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c.cl))
        item.name = name
        return item
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {
        if let option = routeChoice.userInfo as? ScoredRoute { map.show(route: option.candidate.polyline) }
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        guard let option = routeChoice.userInfo as? ScoredRoute else { return }
        // The phone screen is already guiding: two navigators would give conflicting turns.
        guard model.navigationOwner == nil || model.navigationOwner === self else { return }
        model.navigationOwner = self
        tripToken = UUID()
        refreshManeuvers = true
        mapTemplate.hideTripPreviews()
        self.trip = trip
        route = option.candidate
        guide = NavigationGuide(route: option.candidate)
        lastIndex = nil
        session = mapTemplate.startNavigationSession(for: trip)
        map.show(route: option.candidate.polyline)
        voice.enabled = model.settings.speakAlerts
        positionChanged()
    }

    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        endNavigation(arrived: false)
    }

    // MARK: Guidance

    private func positionChanged() {
        // Only a recent, accurate fix moves the map or the guide.
        guard let position = model.guidanceFix else { return }
        var heading = 0.0
        if let last = lastPosition, Geo.haversine(last, position) > 4 { heading = Geo.bearing(last, position) }
        lastPosition = position
        map.follow(position, heading: heading)
        guard var guide, let session, let route else { return }
        let state = guide.update(position: position)
        self.guide = guide
        if state.hasArrived {
            voice.speak("You have arrived")
            endNavigation(arrived: true)
            return
        }
        if state.isOffRoute { reroute(from: position, route: route) }
        publish(state, session: session, route: route)
        if let prompt = state.prompt, route.steps.indices.contains(prompt.stepIndex) {
            voice.enabled = model.settings.speakAlerts
            voice.speak(NavigationSpeech.text(for: prompt, step: route.steps[prompt.stepIndex], imperial: Format.usesImperialUnits))
        }
    }

    /// Hands CarPlay the next maneuver and the running estimates.
    private func publish(_ state: GuidanceState, session: CPNavigationSession, route: RouteCandidate) {
        let remaining = CPTravelEstimates(distanceRemaining: Measurement(value: state.remainingMeters, unit: .meters),
                                          timeRemaining: state.remainingSeconds)
        if let trip { template.updateEstimates(remaining, for: trip) }

        let toNext = CPTravelEstimates(distanceRemaining: Measurement(value: state.distanceToNextMeters, unit: .meters),
                                       timeRemaining: route.durationSeconds * state.distanceToNextMeters / max(route.distanceMeters, 1))
        if state.nextIndex != lastIndex || session.upcomingManeuvers.isEmpty || refreshManeuvers {
            refreshManeuvers = false
            lastIndex = state.nextIndex
            var maneuvers: [CPManeuver] = []
            for step in [state.next, state.following].compactMap({ $0 }) {
                maneuvers.append(Self.maneuver(for: step))
            }
            if maneuvers.isEmpty {
                // The provider gave no steps: say so instead of inventing turns.
                let m = CPManeuver()
                m.instructionVariants = ["Follow the route"]
                m.symbolImage = UIImage(systemName: "arrow.up")
                maneuvers = [m]
            }
            session.upcomingManeuvers = maneuvers
        }
        if let first = session.upcomingManeuvers.first { session.updateEstimates(toNext, for: first) }
    }

    private static func maneuver(for step: RouteStep) -> CPManeuver {
        let m = CPManeuver()
        m.instructionVariants = [step.instruction]
        m.symbolImage = UIImage(systemName: step.symbolName)
        return m
    }

    private func reroute(from position: Coordinate, route: RouteCandidate) {
        guard !rerouting, Date().timeIntervalSince(lastRerouteAt) > 10, let destination = route.polyline.last else { return }
        rerouting = true
        lastRerouteAt = Date()
        let token = tripToken
        Task { [weak self] in
            guard let self else { return }
            let result = try? await self.model.session.planner.plan(from: position, to: destination)
            self.rerouting = false
            // The trip may have ended or been replaced while this was in flight.
            guard token == self.tripToken, self.session != nil, let planned = result else { return }
            let candidate = RouteCandidate(polyline: planned.polyline, distanceMeters: planned.distanceMeters,
                                           durationSeconds: planned.durationSeconds, steps: planned.steps)
            self.route = candidate
            self.guide = NavigationGuide(route: candidate)
            self.lastIndex = nil
            self.refreshManeuvers = true
            self.map.show(route: candidate.polyline)
            self.voice.speak("Route updated")
        }
    }

    private func endNavigation(arrived: Bool) {
        if arrived { session?.finishTrip() } else { session?.cancelTrip() }
        tripToken = UUID()
        if model.navigationOwner === self { model.navigationOwner = nil }
        session = nil
        trip = nil
        guide = nil
        route = nil
        lastIndex = nil
        map.show(route: nil)
    }
}
#endif
