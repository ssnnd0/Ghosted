// Shared state for the Map and Setup tabs. iOS-only.

#if os(iOS)
import Foundation
import GhostedCore

/// Owns the camera index, the planner, the device session and the user's settings, so the Map
/// and Setup tabs work on the same objects. Before this, the single shell screen built its own.
@MainActor
final class AppModel {
    private(set) var cameras: CameraQuadtree
    let session: SpoofingSession
    private(set) var settings: AppSettings
    private(set) var places: LocationBook

    /// Observers are plain closures keyed by owner, so a screen that goes away stops listening.
    private var cameraObservers: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private var phaseObservers: [ObjectIdentifier: @MainActor (SpoofingSession.Phase) -> Void] = [:]

    static let camerasURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("cameras.geojson")

    private static let settingsKey = "GhostedSettings"
    private static let placesKey = "GhostedPlaces"
    private static let lastOriginKey = "GhostedLastOrigin"
    private static let satelliteKey = "GhostedSatelliteMap"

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

        // A missing cameras.geojson must not stop the app; avoidance and alerts go inert.
        let index = (try? CameraLoader.loadGeoJSON(Self.camerasURL)) ?? CameraQuadtree()
        cameras = index
        var planner = RoutePlanner.makeDefault(cameras: index)
        planner.config.radius = loaded.avoidanceRadiusMeters
        session = SpoofingSession(cameras: index, planner: planner, alertRadius: loaded.alertRadiusMeters)
        session.speaksAlerts = loaded.speakAlerts
        session.onPhaseChange = { [weak self] phase in
            self?.phaseObservers.values.forEach { $0(phase) }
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

    /// Satellite imagery with road names instead of the muted standard map.
    var satelliteMap: Bool {
        get { UserDefaults.standard.bool(forKey: Self.satelliteKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.satelliteKey)
            mapStyleObservers.values.forEach { $0() }
        }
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
            case .busy: return "End the current drive before importing cameras."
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
        cameras = index
        rebuild()
        cameraObservers.values.forEach { $0() }
        planningChangedNow()
        return index.count
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        next.normalize()
        guard next != settings else { return }
        let planningChanged = next.avoidanceRadiusMeters != settings.avoidanceRadiusMeters
        let alertsChanged = next.alertRadiusMeters != settings.alertRadiusMeters
        settings = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        session.speaksAlerts = next.speakAlerts
        // Voice or speed changes must not throw away route options; only planning inputs do.
        if planningChanged || alertsChanged { rebuild() }
        if planningChanged { planningChangedNow() }
    }

    func savePlace(named name: String, at coordinate: Coordinate) {
        places.upsert(SavedLocation(name: name, coordinate: coordinate))
        if let data = try? places.encoded() {
            UserDefaults.standard.set(data, forKey: Self.placesKey)
        }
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

    private func rebuild() {
        var planner = RoutePlanner.makeDefault(cameras: cameras)
        planner.config.radius = settings.avoidanceRadiusMeters
        session.replaceCameras(cameras, planner: planner, alertRadius: settings.alertRadiusMeters)
    }

    // MARK: Runtime contract

    /// Live session state mapped onto the runtime contract. Anything the app cannot observe
    /// stays `.pending` rather than being marked ready optimistically.
    var contractOverrides: [String: RuntimeContractStatus] {
        var overrides: [String: RuntimeContractStatus] = [:]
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

    /// The routing service's host, for the privacy section.
    var routingHost: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let base = (info["GhostedRoutingBaseURL"] as? String) ?? "https://router.project-osrm.org"
        return URL(string: base)?.host ?? base
    }
}
#endif
