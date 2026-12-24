// Shared state for the Map and Setup tabs. iOS-only.

#if os(iOS)
import Foundation
import GhostedCore

/// Owns the camera index, the planner, the device session and the user's settings, so the Map
/// and Setup tabs work on the same objects. Before this, the single shell screen built its own.
@MainActor
final class AppModel {
    /// One model for everything that can be on screen: the phone's window and the CarPlay scene
    /// share it, and either may be created first (CarPlay can launch the app with no phone UI).
    static let shared = AppModel()

    /// Everything known: ALPR, speed and red-light cameras and toll points. Drawn on the map
    /// and used for timing. Routes avoid only `avoidIndex`, and alerts cover only cameras.
    private(set) var cameras: CameraQuadtree
    /// The subset of `cameras` whose kinds the user chose to avoid.
    private(set) var avoidIndex: CameraQuadtree
    /// All camera kinds (no toll points): what route exposure and the "N cam" counts read, so a
    /// camera you chose not to avoid is still reported when a route passes it.
    private(set) var exposureIndex: CameraQuadtree
    let hazardStore = HazardStore.makeDefault()
    let session: SpoofingSession
    private(set) var settings: AppSettings
    private(set) var places: LocationBook
    /// Destinations used recently, offered again on the home sheet.
    private(set) var recents: RecentPlaces
    /// Saved paths (favourite routes), one JSON file each in Documents.
    let paths = RouteLibrary.documentsDefault()
    let real = RealLocationTracker()

    /// Observers are plain closures keyed by owner, so a screen that goes away stops listening.
    private var cameraObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private var phaseObservers: [ObjectIdentifier: @MainActor (SpoofingSession.Phase) -> Void] = [:]

    static let camerasURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("cameras.geojson")

    static let reportsURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("reported-cameras.json")

    /// Cameras the user marked from the map. Kept apart from `cameras.geojson`, so importing a
    /// new export never loses them.
    private(set) var cameraReports: CameraReports

    private static let settingsKey = "GhostedSettings"
    private static let placesKey = "GhostedPlaces"
    private static let recentsKey = "GhostedRecentPlaces"
    private static let lastOriginKey = "GhostedLastOrigin"
    private static let satelliteKey = "GhostedSatelliteMap"
    private static let trafficKey = "GhostedShowsTraffic"
    private static let lookKey = "GhostedMapLook"
    private static let placesFilterKey = "GhostedPlaceFilter"
    private static let modeKey = "GhostedLocationMode"
    private static let carKey = "GhostedCarChoice"
    private static let carTurnsKey = "GhostedCarTurnsByFile"

    /// Default start point while nothing better is known: the demo route's origin (Lower
    /// Manhattan), as the old shell screen used.
    static let demoOrigin = Coordinate(latitude: 40.7128, longitude: -74.0060)
    static let demoDestination = Coordinate(latitude: 40.7580, longitude: -73.9855)

    /// Offline fallback, streamed only when the user explicitly asks for it after a planning
    /// failure. A failure must never silently substitute a different route.
    static let demoRoute: [Coordinate] = [
        Coordinate(latitude: 40.7128, longitude: -74.0060),
        Coordinate(latitude: 40.7304, longitude: -73.9866),
        Coordinate(latitude: 40.7484, longitude: -73.9857),
        Coordinate(latitude: 40.7580, longitude: -73.9855),
    ]

    init() {
        let defaults = UserDefaults.standard
        var loaded = defaults.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
        loaded.normalize()
        settings = loaded
        places = defaults.data(forKey: Self.placesKey).map(LocationBook.decodeOrEmpty) ?? LocationBook()
        recents = defaults.data(forKey: Self.recentsKey).map(RecentPlaces.decodeOrEmpty) ?? RecentPlaces()
        schedule = defaults.data(forKey: Self.scheduleKey).map(TripSchedule.decodeOrEmpty) ?? TripSchedule()

        // A missing cameras.geojson must not stop the app; avoidance and alerts go inert.
        let reports = (try? Data(contentsOf: Self.reportsURL)).map(CameraReports.decode) ?? CameraReports()
        let index = Self.makeIndex(base: (try? CameraLoader.loadGeoJSON(Self.camerasURL)) ?? CameraQuadtree(),
                                   reports: reports, store: hazardStore)
        cameraReports = reports
        cameras = index
        let built = Self.makePlanner(all: index, settings: loaded)
        avoidIndex = built.avoid
        exposureIndex = built.alerts
        session = SpoofingSession(cameras: built.alerts, planner: built.planner, alertRadius: loaded.alertRadiusMeters)
        session.beforePlan = { [weak self] origin, destination in
            await self?.ensureHazards(from: origin, to: destination)
        }
        session.speaksAlerts = loaded.speakAlerts
        session.onPhaseChange = { [weak self] phase in
            self?.status?.refresh()
            self?.applyPending()
            self?.phaseObservers.values.forEach { $0(phase) }
        }
        session.onSimulatedChange = { [weak self] position in
            guard let self else { return }
            // The real tracker must stop listening before the first simulated fix reaches it.
            self.real.setSimulating(position != nil)
            // Only the on/off change matters to the status; route ticks fire this every second.
            let simulating = position != nil
            if simulating != self.wasSimulating { self.wasSimulating = simulating; self.status?.refresh() }
            self.notifyLocation()
        }
        real.onChange = { [weak self] in self?.notifyLocation() }

        // Widget and Live Activity: follow the session, including repairs the phase hides.
        let publisher = StatusPublisher(session: session, mode: { [weak self] in self?.mode ?? .drive })
        status = publisher
        session.onHealthChange = { [weak publisher] newDrop in publisher?.refresh(newDrop: newDrop) }
    }

    /// Publishes run state and stability to the widget, Lock Screen and Dynamic Island.
    private(set) var status: StatusPublisher?
    private var wasSimulating = false

    // MARK: Real and simulated position

    private var locationObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observeLocation(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        locationObservers[ObjectIdentifier(owner)] = handler
    }

    private var didRefreshNearby = false

    private func notifyLocation() {
        // First time we know where the phone really is: pull in the cameras around it.
        if !didRefreshNearby, LocationPresentation.freshCoordinate(real.fix) != nil {
            didRefreshNearby = true
            refreshHazardsNearby()
        }
        locationObservers.values.forEach { $0() }
    }

    /// Real and simulated positions together, for the markers and the status card.
    var presentation: LocationPresentation {
        LocationPresentation(real: real.fix, simulated: session.simulatedPosition)
    }

    /// Where a new trip starts: the simulated position while simulating, else the real one,
    /// else wherever the last plan started.
    var currentOrigin: Coordinate {
        session.simulatedPosition ?? LocationPresentation.freshCoordinate(real.fix) ?? lastOrigin
    }

    /// A position good enough to steer by: the simulated one, or a real fix that is recent and
    /// accurate. Unlike `currentOrigin` it never falls back to a stored or default coordinate.
    var guidanceFix: Coordinate? {
        if let simulated = session.simulatedPosition { return simulated }
        guard let fix = real.fix, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 80,
              abs(fix.timestamp.timeIntervalSinceNow) < 15 else { return nil }
        return fix.coordinate
    }

    /// Whichever navigator (phone screen or CarPlay) is guiding now. Only one may speak and
    /// follow the position, or the two would give conflicting turns.
    weak var navigationOwner: AnyObject?

    /// The mode last used, so the app opens on it.
    var mode: LocationMode {
        get { UserDefaults.standard.string(forKey: Self.modeKey).flatMap(LocationMode.init(rawValue:)) ?? .drive }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.modeKey)
            status?.refresh()
        }
    }

    var hasCameras: Bool { cameras.count > 0 }

    /// Where the last plan started, so the From field is not reset to the demo every time.
    var lastOrigin: Coordinate {
        get {
            CoordinateInput.parseIfValid(UserDefaults.standard.string(forKey: Self.lastOriginKey)) ?? Self.demoOrigin
        }
        set { UserDefaults.standard.set(CoordinateInput.format(newValue), forKey: Self.lastOriginKey) }
    }

    /// How the planning map looks. Before looks existed there was only a satellite switch, so
    /// an old "on" opens as Hybrid.
    var mapLook: MapLook {
        get {
            if let raw = UserDefaults.standard.string(forKey: Self.lookKey), let look = MapLook(rawValue: raw) {
                return look
            }
            return UserDefaults.standard.bool(forKey: Self.satelliteKey) ? .hybrid : .muted
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.lookKey)
            mapStyleObservers.values.forEach { $0() }
        }
    }

    /// Which kinds of places are pinned on the planning map.
    var placeFilter: PlaceFilter {
        get { UserDefaults.standard.string(forKey: Self.placesFilterKey).flatMap(PlaceFilter.init(rawValue:)) ?? .all }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.placesFilterKey)
            mapStyleObservers.values.forEach { $0() }
        }
    }

    /// Where imported 3D car files are kept (Application Support/CarModels).
    let carStore: CarModelStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return CarModelStore(directory: base.appendingPathComponent("CarModels", isDirectory: true))
    }()

    /// The car shown for the real and simulated positions in Drive. A choice whose file has since
    /// gone is shown as the default (see `CarSceneBuilder`) without forgetting the choice.
    var carChoice: CarChoice {
        get { UserDefaults.standard.string(forKey: Self.carKey).flatMap(CarChoice.init(rawValue:)) ?? .default }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.carKey)
            carObservers.values.forEach { $0() }
        }
    }

    /// Extra quarter-turns (0...3) applied to an imported model whose front doesn't face the way
    /// this app expects. Files vary, and there is no standard for which end is the front.
    /// Kept per imported file, so each model remembers its own turn.
    var carQuarterTurns: Int {
        get {
            guard case .custom(let name) = carChoice else { return 0 }
            let saved = UserDefaults.standard.dictionary(forKey: Self.carTurnsKey) as? [String: Int]
            return ((saved?[name] ?? 0) % 4 + 4) % 4
        }
        set {
            guard case .custom(let name) = carChoice else { return }
            var saved = (UserDefaults.standard.dictionary(forKey: Self.carTurnsKey) as? [String: Int]) ?? [:]
            saved[name] = ((newValue % 4) + 4) % 4
            UserDefaults.standard.set(saved, forKey: Self.carTurnsKey)
            carObservers.values.forEach { $0() }
        }
    }
    private var carObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observeCar(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        carObservers[ObjectIdentifier(owner)] = handler
    }

    /// Satellite imagery (with or without labels), for Drive mode and the Settings switch.
    var satelliteMap: Bool {
        get { mapLook == .satellite || mapLook == .hybrid }
        set { mapLook = newValue ? .hybrid : .muted }
    }
    /// Live traffic colours on the maps (MapKit's own overlay). Off until switched on.
    var showsTraffic: Bool {
        get { UserDefaults.standard.bool(forKey: Self.trafficKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.trafficKey)
            mapStyleObservers.values.forEach { $0() }
        }
    }

    /// Ask Apple for the current trip time so ETAs and simulated drives reflect traffic. On by default.
    var liveTrafficETA: Bool {
        get { TrafficEstimator.isEnabled }
        set { UserDefaults.standard.set(newValue, forKey: TrafficEstimator.enabledKey) }
    }
    private var mapStyleObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observeMapStyle(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        mapStyleObservers[ObjectIdentifier(owner)] = handler
    }

    /// "1.0 (12)" from the bundle, for Settings → About.
    var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    // MARK: Observation

    func observeCameras(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        cameraObservers[ObjectIdentifier(owner)] = handler
    }

    func observePhase(_ owner: AnyObject, _ handler: @escaping @MainActor (SpoofingSession.Phase) -> Void) {
        phaseObservers[ObjectIdentifier(owner)] = handler
    }

    // MARK: Changes

    enum ImportError: LocalizedError {
        case empty
        case busy
        var errorDescription: String? {
            switch self {
            case .empty: return "That file has no camera points in it."
            case .busy: return "End the current drive before changing cameras."
            }
        }
    }

    /// Replace the camera export with `url` (from the document picker), then rebuild the planner
    /// and the alert manager from it. Returns the number of cameras loaded.
    @discardableResult
    func importCameras(from url: URL) throws -> Int {
        guard !session.isStreaming else { throw ImportError.busy }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        // The loader drops points outside valid latitude/longitude; a file with none must not
        // replace the working export.
        let index = try CameraLoader.loadGeoJSON(data: data)
        guard index.count > 0 else { throw ImportError.empty }
        try data.write(to: Self.camerasURL, options: .atomic)
        let imported = index.count
        cameras = Self.makeIndex(base: index, reports: cameraReports, store: hazardStore)
        rebuild()
        cameraObservers.values.forEach { $0() }
        planningChangedNow()
        return imported
    }

    // MARK: Reported cameras

    /// Marks a camera the map doesn't show. Takes effect for avoidance and alerts straight away.
    @discardableResult
    func reportCamera(at coordinate: Coordinate, direction: Double?, note: String) throws -> ReportedCamera {
        guard !session.isStreaming else { throw ImportError.busy }
        var next = cameraReports
        let report = try next.add(at: coordinate, direction: direction, note: note, existing: cameras)
        try next.encoded().write(to: Self.reportsURL, options: .atomic)
        cameraReports = next
        cameras.insert(report.node)
        rebuild()
        cameraObservers.values.forEach { $0() }
        planningChangedNow()
        return report
    }

    /// Removes one of the user's own reports (imported cameras cannot be removed here).
    func removeReportedCamera(id: Int64) throws {
        guard !session.isStreaming else { throw ImportError.busy }
        var next = cameraReports
        next.remove(id: id)
        try next.encoded().write(to: Self.reportsURL, options: .atomic)
        cameraReports = next
        // The index has no delete, so rebuild it from the import plus the remaining reports.
        cameras = Self.makeIndex(base: (try? CameraLoader.loadGeoJSON(Self.camerasURL)) ?? CameraQuadtree(),
                                 reports: next, store: hazardStore)
        rebuild()
        cameraObservers.values.forEach { $0() }
        planningChangedNow()
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        next.normalize()
        guard next != settings else { return }
        let planningChanged = next.avoidanceRadiusMeters != settings.avoidanceRadiusMeters
            || next.avoidedKinds != settings.avoidedKinds
            || next.roadAvoidance != settings.roadAvoidance
        let importTurnedOn = next.autoImportHazards && !settings.autoImportHazards
        let alertsChanged = next.alertRadiusMeters != settings.alertRadiusMeters
        settings = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        session.speaksAlerts = next.speakAlerts
        // Voice or speed changes must not throw away route options; only planning inputs do.
        if planningChanged || alertsChanged { rebuild() }
        if planningChanged { planningChangedNow() }
        if importTurnedOn { refreshHazardsNearby() }
    }

    func savePlace(named name: String, at coordinate: Coordinate, kind: PinKind = .pin) {
        // Home and Work are single slots: saving a new one replaces the old.
        if kind == .home || kind == .work, let old = places.first(of: kind), old.name != name {
            places.remove(id: old.id)
        }
        places.upsert(SavedLocation(name: name, coordinate: coordinate, kind: kind))
        persistPlaces()
    }

    func deletePlace(id: UUID) {
        guard places.remove(id: id) else { return }
        persistPlaces()
    }

    func setKind(_ kind: PinKind, forPlace id: UUID) {
        guard var place = places.items.first(where: { $0.id == id }) else { return }
        // Home and Work are single slots: taking one over frees it from the previous pin.
        if kind == .home || kind == .work, let old = places.first(of: kind), old.id != id {
            places.remove(id: old.id)
        }
        place.kind = kind
        places.upsert(place)
        persistPlaces()
    }

    func recordRecent(name: String, coordinate: Coordinate) {
        recents.record(name: name, coordinate: coordinate)
        persistRecents()
    }

    func clearRecents() {
        recents.clear()
        persistRecents()
    }

    private func persistRecents() {
        if let data = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(data, forKey: Self.recentsKey)
        }
        placesObservers.values.forEach { $0() }
    }

    private func persistPlaces() {
        if let data = try? places.encoded() {
            UserDefaults.standard.set(data, forKey: Self.placesKey)
        }
        placesObservers.values.forEach { $0() }
    }

    private var placesObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observePlaces(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        placesObservers[ObjectIdentifier(owner)] = handler
    }

    // MARK: Scheduled trips

    private static let scheduleKey = "GhostedSchedule"
    private(set) var schedule: TripSchedule = .init()
    private var scheduleObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observeSchedule(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        scheduleObservers[ObjectIdentifier(owner)] = handler
    }

    @discardableResult
    func scheduleTrip(name: String, mode: LocationMode, destination: Coordinate, at start: Date) throws -> ScheduledTrip {
        var next = schedule
        let trip = try next.add(name: name, mode: mode, destination: destination, at: start)
        UserDefaults.standard.set(try next.encoded(), forKey: Self.scheduleKey)
        schedule = next
        TripNotifier.schedule(trip)
        scheduleObservers.values.forEach { $0() }
        return trip
    }

    func cancelTrip(id: UUID) {
        var next = schedule
        next.remove(id: id)
        schedule = next
        TripNotifier.cancel(id)
        persistSchedule()
    }

    /// Trips whose time has come, and those that were missed. Both are removed from the list.
    func takeDueTrips() -> (due: [ScheduledTrip], missed: [ScheduledTrip]) {
        guard !schedule.items.isEmpty else { return ([], []) }
        var next = schedule
        let result = next.take()
        guard !result.due.isEmpty || !result.missed.isEmpty else { return result }
        schedule = next
        (result.due + result.missed).forEach { TripNotifier.cancel($0.id) }
        persistSchedule()
        return result
    }

    private func persistSchedule() {
        if let data = try? schedule.encoded() { UserDefaults.standard.set(data, forKey: Self.scheduleKey) }
        scheduleObservers.values.forEach { $0() }
    }

    // MARK: Favourite paths

    /// Saves the route about to be driven under `name`, replacing a path with the same name.
    @discardableResult
    func savePath(named name: String, mode: LocationMode, option: ScoredRoute,
                  origin: Coordinate, destination: Coordinate) throws -> SavedRoute {
        let route = SavedRoute(name: name, origin: origin, destination: destination,
                               polyline: option.candidate.polyline,
                               distanceMeters: option.distanceMeters,
                               durationSeconds: option.durationSeconds,
                               cameraHitIDs: option.hits.map(\.camera.id),
                               provider: "", mode: mode.rawValue)
        let saved = try paths.save(route)
        placesObservers.values.forEach { $0() }
        return saved
    }

    func deletePath(named name: String) throws {
        _ = try paths.delete(named: name)
        placesObservers.values.forEach { $0() }
    }

    enum GPXImportError: LocalizedError {
        case tooLarge
        case tooManyPoints
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "That GPX file is larger than 5 MB."
            case .tooManyPoints: return "That GPX file has more than 50,000 points."
            }
        }
    }

    nonisolated static let gpxMaxBytes = 5_000_000
    nonisolated static let gpxMaxPoints = 50_000

    /// Saves a GPX file as a path, or as a pin when it holds a single point. The mode is the
    /// caller's choice: a GPX file does not say how it was travelled. Reading and parsing happen
    /// off the main thread; the result is the saved name, for the confirmation toast.
    func importGPX(from url: URL, mode: LocationMode) async throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let points = try await Task.detached { () -> [Coordinate] in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= Self.gpxMaxBytes else { throw GPXImportError.tooLarge }
            let text = try String(contentsOf: url, encoding: .utf8)
            let parsed = try GPX.parse(text)
            guard parsed.count <= Self.gpxMaxPoints else { throw GPXImportError.tooManyPoints }
            return parsed
        }.value
        guard let first = points.first, let last = points.last else { throw GPXError.noPoints }
        let base = url.deletingPathExtension().lastPathComponent
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Imported" : trimmed

        if points.count == 1 {
            // One waypoint is a place, not a path.
            let name = uniqueName(title, taken: places.items.map(\.name))
            places.upsert(SavedLocation(name: name, coordinate: first))
            persistPlaces()
            return name
        }
        let length = RoutePath(points).length
        // Never replace an existing path just because the file has the same name.
        let name = uniqueName(title, taken: paths.allOrEmpty().map(\.name))
        let route = SavedRoute(name: name, origin: first, destination: last,
                               polyline: points, distanceMeters: length,
                               durationSeconds: length / (mode.travel ?? .driving).speed,
                               provider: "GPX", mode: mode.rawValue)
        let saved = try paths.save(route)
        placesObservers.values.forEach { $0() }
        return saved.name
    }

    private func uniqueName(_ wanted: String, taken: [String]) -> String {
        let lowered = Set(taken.map { $0.lowercased() })
        guard lowered.contains(wanted.lowercased()) else { return wanted }
        var n = 2
        while lowered.contains("\(wanted) \(n)".lowercased()) { n += 1 }
        return "\(wanted) \(n)"
    }

    /// Bumped whenever the camera data or the avoidance buffer changes. Route options record the
    /// value they were planned with, so stale options are never driven.
    private(set) var planningGeneration = 0
    private var planningObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func observePlanning(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        planningObservers[ObjectIdentifier(owner)] = handler
    }

    private func planningChangedNow() {
        planningGeneration += 1
        planningObservers.values.forEach { $0() }
    }

    /// The demo-server warning, only when the configured service really is the public demo.
    var routingWarning: String? {
        routingHost == "router.project-osrm.org"
            ? "Routing uses the public OSRM demo server: rate-limited, with no uptime guarantee."
            : nil
    }

    /// Work refused while a drive was streaming, applied as soon as it is safe: a new planner
    /// from changed settings, and a cache reload after a download that finished mid-drive.
    private var pendingRebuild = false
    private var pendingReload = false

    private func rebuild() {
        let built = Self.makePlanner(all: cameras, settings: settings)
        if session.replaceCameras(built.alerts, planner: built.planner, alertRadius: settings.alertRadiusMeters) {
            avoidIndex = built.avoid
            exposureIndex = built.alerts
            pendingRebuild = false
        } else {
            pendingRebuild = true
        }
    }

    private func reloadIndex() {
        cameras = Self.makeIndex(base: (try? CameraLoader.loadGeoJSON(Self.camerasURL)) ?? CameraQuadtree(),
                                 reports: cameraReports, store: hazardStore)
        pendingReload = false
        rebuild()
        cameraObservers.values.forEach { $0() }
    }

    /// Applies anything deferred by a drive. Called when the session changes phase and before
    /// every plan, so the next route always uses the settings and cameras on screen.
    private func applyPending() {
        guard !session.isStreaming else { return }
        if pendingReload { reloadIndex() }
        else if pendingRebuild { rebuild() }
    }

    /// The planner, the avoidance index and the alert index for one set of settings.
    private static func makePlanner(all: CameraQuadtree, settings: AppSettings)
        -> (planner: RoutePlanner, avoid: CameraQuadtree, alerts: CameraQuadtree) {
        let avoid = all.filtered(kinds: settings.avoidedKinds)
        let cameraKinds = all.filtered(kinds: Set(HazardKind.allCases.filter(\.isCamera)))
        var planner = RoutePlanner.makeDefault(cameras: avoid, hazards: all, exposure: cameraKinds,
                                               avoiding: settings.roadAvoidance)
        planner.config.radius = settings.avoidanceRadiusMeters
        return (planner, avoid, cameraKinds)
    }

    /// The user's own import and reports, plus everything downloaded from OpenStreetMap.
    /// Downloaded points within 8 m of a same-kind point already there are dropped.
    private static func makeIndex(base: CameraQuadtree, reports: CameraReports,
                                  store: HazardStore) -> CameraQuadtree {
        // Reports go in first, so a downloaded copy of a camera you reported is the one dropped.
        reports.merge(into: base)
        for record in store.allRecords() { base.insertUnlessDuplicate(record.node) }
        return base
    }

    // MARK: Cameras and tolls from OpenStreetMap

    /// What the last download did, for Settings.
    private(set) var hazardStatus = "Not downloaded yet."
    private var failedTiles: [HazardTile: Date] = [:]
    private var hazardRefresh: Task<Void, Never>?

    /// Fetches what a trip will pass, waiting only briefly. Called just before planning, so the
    /// route can avoid cameras in a place the app has never seen.
    func ensureHazards(from origin: Coordinate, to destination: Coordinate) async {
        applyPending()
        guard settings.autoImportHazards else { return }
        // 12 s is shorter than one retry pause, so planning asks once per tile and moves on.
        await refreshHazards(HazardTile.corridor(from: origin, to: destination), within: 12, retryBusy: false)
    }

    /// Fetches the tiles around where the phone is (or last was), in the background.
    func refreshHazardsNearby(force: Bool = false) {
        guard force || settings.autoImportHazards, hazardRefresh == nil else { return }
        let centre = HazardTile(containing: currentOrigin)
        let tiles = (-1...1).flatMap { dr in (-1...1).map { HazardTile(row: centre.row + dr, col: centre.col + $0) } }
        hazardRefresh = Task { [weak self] in
            await self?.refreshHazards(tiles, within: 240, force: force)
            self?.hazardRefresh = nil
            self?.planningChangedNow()
        }
    }

    /// `force` fetches even fresh tiles (the Download again button); the old files stay until a
    /// replacement arrives, because a tile is only overwritten on success.
    private func refreshHazards(_ tiles: [HazardTile], within seconds: TimeInterval, force: Bool = false,
                                retryBusy: Bool = true) async {
        let now = Date()
        let wanted = tiles.filter { tile in
            (force || hazardStore.needsFetch(tile)) && (failedTiles[tile].map { now.timeIntervalSince($0) > 300 } ?? true)
        }
        guard !wanted.isEmpty else { return }
        let outcome = await hazardStore.fetch(wanted, within: seconds, retryBusy: retryBusy)
        for tile in outcome.failed { failedTiles[tile] = now }
        // Tiles cut off by the timeout are neither fetched nor failed; they are tried again next time.
        if outcome.fetched.isEmpty {
            if let error = outcome.firstError { hazardStatus = error }
            return
        }
        for tile in outcome.fetched { failedTiles[tile] = nil }
        if session.isStreaming {
            pendingReload = true
            hazardStatus = "Downloaded; applies after this drive."
            return
        }
        reloadIndex()
        let total = cameras.count
        hazardStatus = "\(total) cameras and toll points loaded, updated \(Date().formatted(date: .omitted, time: .shortened))."
        if !outcome.failed.isEmpty {
            hazardStatus += " \(Format.count(outcome.failed.count, "area")) couldn't be downloaded yet; Download again retries them."
        }
    }

    /// Counts for Settings.
    var hazardCounts: [(kind: HazardKind, count: Int)] {
        HazardKind.allCases.map { ($0, cameras.count(of: $0)) }
    }

    /// Forces a fresh download of the tiles around the current position.
    func redownloadHazardsNearby() {
        let centre = HazardTile(containing: currentOrigin)
        for dr in -1...1 { for dc in -1...1 {
            failedTiles[HazardTile(row: centre.row + dr, col: centre.col + dc)] = nil
        } }
        hazardStatus = "Downloading…"
        refreshHazardsNearby(force: true)
    }

    // MARK: Runtime contract

    /// Live session state mapped onto the runtime contract. Anything the app cannot observe
    /// stays `.pending` rather than being marked ready optimistically.
    var contractOverrides: [String: RuntimeContractStatus] {
        var overrides: [String: RuntimeContractStatus] = [:]
        // Checked on its own, with no tap: the OS version is known the moment the app opens.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        overrides["ios-version"] = (os.majorVersion > 17 || (os.majorVersion == 17 && os.minorVersion >= 4)) ? .ready : .blocked
        if session.phase == .ready {
            overrides["background-mode"] = .ready
            // The session only reaches .ready after the loopback probe, the pairing file and the DDI mount passed.
            overrides["loopback-vpn"] = .ready
            overrides["ddi-mount"] = .ready
        } else if session.tunnelIsUp {
            overrides["loopback-vpn"] = .ready
        }
        if (try? PairingStore.load()) != nil { overrides["pairing-file"] = .ready }
        if hasCameras { overrides["proximity-alerts"] = .ready }
        switch session.phase {
        case .ready: overrides["location-channel"] = .ready
        case .failed: overrides["location-channel"] = .blocked
        case .idle, .starting: break
        }
        return overrides
    }

    /// The foot-routing host Walk also contacts, only when the default routing server is in use
    /// (see `RoutePlanner.makeDefault`). Nil with a custom server, which handles walking itself.
    var walkingHost: String? {
        let info = Bundle.main.infoDictionary ?? [:]
        let base = (info["GhostedRoutingBaseURL"] as? String) ?? "https://router.project-osrm.org"
        return base == "https://router.project-osrm.org" ? "routing.openstreetmap.de" : nil
    }

    /// The routing service's host, for the privacy section.
    var routingHost: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let base = (info["GhostedRoutingBaseURL"] as? String) ?? "https://router.project-osrm.org"
        return URL(string: base)?.host ?? base
    }
}
#endif
