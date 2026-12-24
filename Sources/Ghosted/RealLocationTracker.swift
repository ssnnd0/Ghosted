// The phone's real GPS position, kept separate from the simulated one. iOS-only.

#if os(iOS)
import CoreLocation
import Foundation
import GhostedCore

/// Follows the real position at full accuracy so the map can show it next to the simulated one.
///
/// While a simulation runs, iOS gives the *simulated* position to every app, this one included.
/// So the tracker freezes while simulating and keeps the last real fix, and the UI labels that
/// fix with its age instead of drawing it as live. It thaws a few seconds after the simulation
/// ends, because the first updates after a stop can still carry the simulated position.
@MainActor
final class RealLocationTracker: NSObject, CLLocationManagerDelegate {

    enum Access: Equatable {
        case notDetermined
        case denied
        case precise
        case approximate
    }

    private let manager = CLLocationManager()
    private static let lastFixKey = "GhostedLastRealFix"

    private(set) var fix: RealFix?
    private(set) var access: Access = .notDetermined
    private var frozen = false
    private var thawTask: Task<Void, Never>?
    private var askedForFullAccuracy = false

    /// Fires whenever the fix or the access state changes.
    var onChange: (@MainActor () -> Void)?

    /// How long after a simulation ends before real fixes are trusted again.
    static let thawDelay: Duration = .seconds(5)

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.lastFixKey) {
            fix = try? JSONDecoder().decode(RealFix.self, from: data)
        }
        manager.delegate = self
        // Full accuracy: the best the hardware can do, updating every few metres.
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        refreshAccess()
    }

    /// Asks for permission the first time, then follows the position. Safe to call repeatedly.
    func start() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        refreshAccess()
        guard access == .precise || access == .approximate else { return }
        manager.startUpdatingLocation()
    }

    /// Keeps fixes coming while the phone is locked, for turn-by-turn on real GPS. The
    /// `location` background mode is already declared in Info.plist.
    func setNavigating(_ navigating: Bool) {
        manager.allowsBackgroundLocationUpdates = navigating
    }

    /// Called with `true` when a simulation begins and `false` when it ends.
    func setSimulating(_ simulating: Bool) {
        thawTask?.cancel()
        if simulating {
            frozen = true
            return
        }
        thawTask = Task { [weak self] in
            try? await Task.sleep(for: Self.thawDelay)
            guard let self, !Task.isCancelled else { return }
            self.frozen = false
        }
    }

    private func refreshAccess() {
        let next: Access
        switch manager.authorizationStatus {
        case .notDetermined: next = .notDetermined
        case .denied, .restricted: next = .denied
        case .authorizedAlways, .authorizedWhenInUse:
            next = manager.accuracyAuthorization == .reducedAccuracy ? .approximate : .precise
        @unknown default: next = .denied
        }
        guard next != access else { return }
        access = next
        // The user turned Precise Location off: ask once per launch to use it for this session.
        if next == .approximate, !askedForFullAccuracy {
            askedForFullAccuracy = true
            manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "PreciseLocation")
        }
        onChange?()
    }

    private func ingest(_ incoming: RealFix) {
        guard !frozen, incoming.horizontalAccuracy >= 0 else { return }
        fix = incoming
        // Speed is only for the live display; the stored fix keeps just where and when.
        var stored = incoming
        stored.speed = nil
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.lastFixKey)
        }
        onChange?()
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            self?.start()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let fix = RealFix(coordinate: Coordinate(latitude: last.coordinate.latitude,
                                                 longitude: last.coordinate.longitude),
                          horizontalAccuracy: last.horizontalAccuracy, timestamp: last.timestamp,
                          course: last.course >= 0 ? last.course : nil,
                          speed: last.speed >= 0 ? last.speed : nil)
        Task { @MainActor [weak self] in
            self?.ingest(fix)
        }
    }
}
#endif
