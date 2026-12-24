// Composition root for the on-device spoofing stack. iOS-only.
//
// The classes it wires together live in `Sources/Spoofing/` and `Sources/Alerts/`,
// which are part of the shared SwiftPM/Xcode app module. This file is inside the
// SwiftPM target's source path, so it has to compile on macOS too — hence the guard.

#if os(iOS)
import Foundation
import UIKit
import GhostedCore

/// Composition root for the on-device spoofing stack.
///
/// The five pieces are separate by design, and this is the only place they meet:
///
/// - `IdeviceNativeBackend` — real device bridge on jkcoxson/idevice, compiled only when the
///                           `IDevice` framework is linked; otherwise `IdeviceBackend` (refuses)
/// - `LocalSpoofingManager`— lifecycle state machine: pairing → DDI → channel → heartbeat
/// - `RoutePlanner`         — turn start/end points into a camera-aware route
/// - `RouteStreamer`        — 1 Hz clock around the portable `MovementSimulator`
/// - `BackgroundKeepAlive` — holds the background privileges the stream needs
/// - `ProximityAlertManager`— consumes the *simulated* position, never CoreLocation's
///
/// Every simulated position flows through one seam, `LocalSpoofingManager.setLocation(_:)`,
/// which is where recovery is handled. Nothing here talks to the real GPS stack.
@MainActor
final class SpoofingSession {

    enum Phase: Equatable {
        case idle
        case starting
        case ready
        case failed(String)

        var message: String {
            switch self {
            case .idle: return "Idle — no route streaming"
            case .starting: return "Starting: checking loopback, pairing, DDI… (retrying every second)"
            case .ready: return "Ready — location channel open, heartbeat live"
            case .failed(let why): return "Blocked: \(why)"
            }
        }
    }

    private(set) var phase: Phase = .idle { didSet { onPhaseChange?(phase) } }

    /// A failed session is retryable; a ready or in-flight one is not.
    var canStart: Bool {
        switch phase {
        case .ready, .starting: return false
        case .idle, .failed: return true
        }
    }

    /// Where the disk image files live. The import button on the Connect screen copies into here.
    static var ddiDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DDI", isDirectory: true)
    }

    /// True once the WireGuard app has completed a handshake with the responder.
    // The responder needs CryptoKit, which every iPhone has; the Linux type-check host does not.
    #if canImport(CryptoKit)
    var tunnelIsUp: Bool { tunnelEndpoint.isUp }

    /// What the loopback tunnel responder is doing, for the Connect screen.
    var tunnelStatus: String { tunnelEndpoint.statusText }
    #else
    var tunnelIsUp: Bool { false }
    var tunnelStatus: String { "Unavailable on this platform" }
    #endif

    var onPhaseChange: (@MainActor (Phase) -> Void)?
    /// The manager's own state, which `phase` hides: it says `.ready` while the connection is
    /// being repaired. The widget and Live Activity need the difference.
    private(set) var managerState: LocalSpoofingManager.State = .idle
    /// Fired when `managerState` changes, and once per connection drop.
    var onHealthChange: (@MainActor (_ newDrop: Bool) -> Void)?
    var onAlert: (@MainActor (ProximityAlertManager.Alert) -> Void)?
    /// Fired when a route finishes planning, successfully or not.
    var onRoutePlanned: (@MainActor (Result<PlannedRoute, Error>) -> Void)?
    /// Every simulated position the device accepted. Drives the map and trip progress.
    var onProgress: (@MainActor (MovementUpdate) -> Void)?
    /// A drive ended on its own: arrival, or the stream failing for good.
    var onDriveEnded: (@MainActor (RouteStreamer.Ending) -> Void)?

    /// Where the device is being told it is right now, or nil when the real location is in use.
    /// Set before the first position is sent, so the real-location tracker freezes in time.
    private(set) var simulatedPosition: Coordinate? {
        didSet { if simulatedPosition != oldValue { onSimulatedChange?(simulatedPosition) } }
    }
    var onSimulatedChange: (@MainActor (Coordinate?) -> Void)?

    /// Keeps the position alive after a teleport or an arrival.
    private var holdTask: Task<Void, Never>?
    /// The `operation` value that belongs to the joystick, if it is the current owner.
    private var manualOperation: Int?
    /// Bumped by every operation that moves the position. A write that was already in flight when
    /// a newer operation began must not claim the position afterwards.
    private var operation = 0
    /// How often a held position is re-sent, with a metre of drift, so it reads like a phone
    /// standing still and a dropped tunnel is repaired by the manager within seconds.
    static let holdInterval: Duration = .seconds(5)
    static let holdDriftMeters = 1.5

    private let manager: LocalSpoofingManager
    /// Answers the WireGuard app's tunnel on 127.0.0.1:51820 so it loops back to this phone.
    #if canImport(CryptoKit)
    private let tunnelEndpoint: LoopbackTunnelEndpoint
    #endif
    private(set) var planner: RoutePlanner
    private var alerts: ProximityAlertManager?
    private var streamer: RouteStreamer?
    private var keepAlive: BackgroundKeepAlive?
    /// Set while the user is switching to the WireGuard app, so a failed start does not drop the
    /// background privileges the tunnel's responder needs.
    private var holdForTunnel = false

    /// The route currently streaming, so the UI can show exposure progress against it.
    private(set) var activeRoute: PlannedRoute?

    /// - Parameter cameras: prebuilt camera index. Pass an empty quadtree when no
    ///   GeoJSON export is present — proximity alerts are then simply inert and route
    ///   planning skips avoidance rather than failing.
    init(cameras: CameraQuadtree, planner: RoutePlanner? = nil,
         alertRadius: Double = AppSettings.defaultAlertRadius) {
        let ddiDirectory = Self.ddiDirectory
        var config = LocalSpoofingManager.Config(ddiDirectory: ddiDirectory, prepareDiskImage: {
            try await DiskImageProvisioner.ensureInstalled(at: ddiDirectory)
        })

        config.detectCellularBlock = Self.cellularAssistEnabled
        config.directLink = Self.directLinkEnabled

        #if canImport(CryptoKit)
        let endpoint = LoopbackTunnelEndpoint()
        tunnelEndpoint = endpoint
        config.tunnelDiagnostics = { endpoint.diagnostics }
        #endif

        // The real backend exists only once the IDevice XCFramework is linked (see XCODE.md).
        // Without it the app keeps the backend that refuses to start rather than pretending.
        #if canImport(IDevice)
        let backend: DeveloperServicesBackend = IdeviceNativeBackend(host: config.loopbackHost)
        #else
        let backend: DeveloperServicesBackend = IdeviceBackend()
        #endif

        manager = LocalSpoofingManager(backend: backend, config: config)

        let resolvedPlanner = planner ?? RoutePlanner.makeDefault(cameras: cameras)
        self.planner = resolvedPlanner

        alerts = nil
        // Only safe once every stored property is initialised.
        alerts = makeAlerts(cameras, radius: alertRadius)

        // Listen from launch: the WireGuard app retries its handshake, and the tunnel must find us.
        #if canImport(CryptoKit)
        tunnelEndpoint.start()
        #endif

        watchManager()
    }

    /// Follows the manager's state stream so drops and repairs reach the status surfaces.
    private func watchManager() {
        let states = manager.states
        Task { @MainActor [weak self] in
            for await state in states {
                guard let self else { return }
                let previous = self.managerState
                self.managerState = state
                // The first repair attempt of a run is the moment the connection dropped.
                var newDrop = false
                if case .recovering(let attempt) = state, attempt == 1 { newDrop = true }
                if state != previous { self.onHealthChange?(newDrop) }
            }
        }
    }

    private func makeAlerts(_ cameras: CameraQuadtree, radius: Double) -> ProximityAlertManager? {
        guard cameras.count > 0 else { return nil }
        let built = ProximityAlertManager(index: cameras, radius: radius)
        built.speaks = speaksAlerts
        built.onAlert = { [weak self] alert in self?.onAlert?(alert) }
        return built
    }

    /// Runs before every plan; the app uses it to download cameras along the trip first.
    var beforePlan: (@MainActor (Coordinate, Coordinate) async -> Void)?

    /// Whether proximity alerts are spoken as well as shown. Haptics fire either way.
    var speaksAlerts = true {
        didSet { alerts?.speaks = speaksAlerts }
    }

    /// Swap in a new camera index (after an import) or new radii (after a settings change).
    /// Refused while a drive is streaming, so a running drive never changes its alert source
    /// underneath the user.
    @discardableResult
    func replaceCameras(_ cameras: CameraQuadtree, planner: RoutePlanner, alertRadius: Double) -> Bool {
        guard !isStreaming else { return false }
        self.planner = planner
        alerts = makeAlerts(cameras, radius: alertRadius)
        return true
    }

    /// True when Start Drive can stream right now. Distinct from `canStart`, which is about
    /// bringing the device session up: after a failed plan the phase stays `.ready`.
    var canDrive: Bool { phase == .ready && !isStreaming }

    /// Route options for the comparison sheet. Plans only; streams nothing.
    func compare(from origin: Coordinate, to destination: Coordinate) async throws -> [ScoredRoute] {
        await beforePlan?(origin, destination)
        return try await planner.compare(from: origin, to: destination)
    }

    /// Stream a route the user picked from the comparison, at the pace of `travel`.
    func drive(option: ScoredRoute, travel: TravelMode = .driving) {
        var profile = travel.profile
        if travel == .driving {
            // Follow this road's speeds and today's traffic instead of one flat pace.
            profile = option.candidate.drivingProfile(multiplier: profile.multiplier)
        }
        drive(route: option.candidate.polyline, profile: profile)
        activeRoute = PlannedRoute(option: option)
    }

    /// Jump straight to `coordinate` and stay there. Throws if the device refuses the position;
    /// nothing is left half-set in that case.
    func teleport(to coordinate: Coordinate) async throws {
        guard phase == .ready else { throw TeleportError.notConnected }
        cancelHold()
        streamer?.stop()
        streamer = nil
        activeRoute = nil
        operation &+= 1
        let mine = operation
        let previous = simulatedPosition
        simulatedPosition = coordinate
        do {
            try await manager.setLocation(coordinate)
        } catch {
            guard mine == operation else { throw error }
            simulatedPosition = previous
            if let previous { startHold(at: previous) }
            throw error
        }
        // A newer teleport, drive or restore began while this write was in flight: it owns the
        // position now.
        guard mine == operation else { return }
        alerts?.update(position: coordinate, heading: nil)
        startHold(at: coordinate)
    }

    enum TeleportError: LocalizedError {
        case notConnected
        var errorDescription: String? { "The location service isn't connected yet." }
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
    }

    private func startHold(at base: Coordinate) {
        cancelHold()
        let manager = self.manager
        let mine = operation
        holdTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.holdInterval)
                if Task.isCancelled { break }
                let drifted = Geo.destination(from: base, bearing: Double.random(in: 0..<360),
                                              meters: Double.random(in: 0...Self.holdDriftMeters))
                do {
                    try await manager.setLocation(drifted)
                    failures = 0
                } catch {
                    // The manager already tried to recover once. A few misses are tolerated;
                    // a run of them means the phone may keep reporting an old position, so say so.
                    failures += 1
                    if failures >= 3 {
                        if let self, mine == self.operation {
                            self.phase = .failed("Lost the location service. The simulated position may be out of date.")
                        }
                        break
                    }
                }
            }
        }
    }

    // MARK: Manual movement (joystick)

    /// Takes over the position from any drive or hold, so the joystick is the only writer.
    /// Returns false when the location service is not connected.
    @discardableResult
    func beginManual(at start: Coordinate) -> Bool {
        guard phase == .ready else { return false }
        cancelHold()
        streamer?.stop()
        streamer = nil
        activeRoute = nil
        operation &+= 1
        manualOperation = operation
        if simulatedPosition == nil { simulatedPosition = start }
        return true
    }

    /// Sends one joystick position. Throws if the device refuses it; the caller decides whether
    /// to keep trying. Ignored once something else (a drive, a teleport, a restore) took over.
    func moveManual(to coordinate: Coordinate, heading: Double?) async throws {
        guard phase == .ready, manualOperation == operation else { return }
        let previous = simulatedPosition
        simulatedPosition = coordinate
        do {
            try await manager.setLocation(coordinate)
        } catch {
            simulatedPosition = previous
            throw error
        }
        alerts?.update(position: coordinate, heading: heading)
    }

    /// Leaves the phone parked where the stick stopped.
    func endManual() {
        guard manualOperation == operation, let here = simulatedPosition else { return }
        manualOperation = nil
        startHold(at: here)
    }

    /// True while Ghosted holds its background privileges (silent audio and background location).
    var isKeepAliveArmed: Bool { keepAlive != nil }

    /// Arms the background privileges. Idempotent. Throws if the audio session cannot start.
    func armBackgroundKeepAlive() throws {
        guard keepAlive == nil else { return }
        let keep = BackgroundKeepAlive()
        try keep.start()
        keepAlive = keep
    }

    /// Keeps Ghosted running while the user goes to the WireGuard app and back. Without this iOS
    /// would suspend Ghosted the moment it left the screen, and the tunnel's handshake would never
    /// reach the responder.
    func holdForTunnelSetup() throws {
        holdForTunnel = true
        try armBackgroundKeepAlive()
    }

    /// Drops the hold. The privileges stay only if a session is starting or running.
    func releaseTunnelHold() {
        holdForTunnel = false
        switch phase {
        case .ready, .starting: break
        case .idle, .failed:
            keepAlive?.stop()
            keepAlive = nil
        }
    }

    /// How many connection attempts this start has made, and why the last one failed. The setup
    /// screens show these while the session keeps trying.
    private(set) var connectAttempt = 0
    private(set) var lastAttemptError: String?
    private var connectCancelled = false

    /// Seconds between connection attempts.
    static let retryInterval: Duration = .seconds(1)

    /// Stops retrying after the current attempt. A running session is left alone; use `stop()` for that.
    func cancelConnecting() {
        connectCancelled = true
    }

    /// Whether Ghosted may switch mobile data off through Shortcuts to connect with Wi-Fi off.
    static let cellularAssistKey = "cellularAssistEnabled"
    static var cellularAssistEnabled: Bool {
        get { UserDefaults.standard.object(forKey: cellularAssistKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: cellularAssistKey) }
    }

    /// Whether Ghosted tries the VPN-free route first (iOS 26.4+, needs the remote-pairing file).
    static let directLinkKey = "directLinkEnabled"
    static var directLinkEnabled: Bool {
        get { UserDefaults.standard.object(forKey: directLinkKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: directLinkKey) }
    }

    /// Mobile data was switched off by the shortcut during this Connect, so it is switched back on after.
    private var dataTurnedOff = false

    private func runShortcut(_ name: String) {
        guard let url = CellularAssist.runURL(name) else { return }
        UIApplication.shared.open(url)
    }

    /// Bring the device session up, then arm the background privileges.
    ///
    /// Keeps trying once a second until it connects. Errors that retrying cannot fix (no pairing
    /// file, a rejected pairing file, an unsupported iOS) stop the loop and show their message;
    /// everything else (the tunnel not up yet, the phone closing a connection) is retried, with the
    /// last failure kept in `lastAttemptError` so the screen can say what is going wrong.
    func start() async {
        guard canStart else { return }
        connectCancelled = false
        await manager.resetDiagnostics()
        connectAttempt = 0
        lastAttemptError = nil
        dataTurnedOff = false
        var blockedAttempts = 0
        while true {
            connectAttempt += 1
            phase = .starting
            do {
                try await manager.start()

                // Must come after the channel opens, and only works because Info.plist
                // declares both background modes — see BackgroundKeepAlive's doc comment.
                try armBackgroundKeepAlive()

                lastAttemptError = nil
                phase = .ready
                if dataTurnedOff { dataTurnedOff = false; runShortcut(CellularAssist.dataOnShortcut) }
                // A position retained from before a reconnect is held again.
                if let held = simulatedPosition, streamer == nil { startHold(at: held) }
                return
            } catch {
                // Don't leave a heartbeat running behind a failed start.
                await manager.stop()
                let message = Self.describe(error)
                let terminal = (error as? SpoofError)?.isTerminal ?? false
                if terminal || connectCancelled {
                    if !holdForTunnel {
                        keepAlive?.stop()
                        keepAlive = nil
                    }
                    phase = .failed(connectCancelled && !terminal ? "Stopped. Last error: \(message)" : message)
                    return
                }
                if case SpoofError.cellularBlocksLoopback = error {
                    blockedAttempts += 1
                    if blockedAttempts == 1 {
                        dataTurnedOff = true
                        runShortcut(CellularAssist.dataOffShortcut)
                    } else if blockedAttempts > 20 {
                        // The shortcut never ran or never switched data off: say how to set it up.
                        dataTurnedOff = false
                        phase = .failed(message + " " + CellularAssist.setupSteps.joined(separator: " "))
                        return
                    }
                }
                lastAttemptError = message
                // Tell observers the attempt count and error changed; the phase itself stays `.starting`.
                onPhaseChange?(phase)
                try? await Task.sleep(for: Self.retryInterval)
            }
        }
    }

    /// Plan a route from `origin` to `destination` and stream it, avoiding camera geofences.
    ///
    /// This is the entry point the UI should use. It reports through `onRoutePlanned` rather
    /// than throwing, so a routing failure cannot take down a button handler, and it streams
    /// nothing if planning fails — an unroutable request must not leave the device streaming a
    /// stale path.
    func planAndDrive(from origin: Coordinate, to destination: Coordinate) async {
        do {
            await beforePlan?(origin, destination)
            let planned = try await planner.plan(from: origin, to: destination)
            guard planned.polyline.count > 1 else { throw RouterError.noRoute }
            onRoutePlanned?(.success(planned))
            drive(route: planned.polyline)
            activeRoute = planned
        } catch {
            // Fail closed: stop whatever was streaming before reporting the failure.
            stopStreaming()
            activeRoute = nil
            onRoutePlanned?(.failure(error))
        }
    }

    /// Stream `route` through the manager at 1 Hz. Replaces any run in progress.
    ///
    /// Prefer `planAndDrive(from:to:)` — this takes an already-planned polyline and therefore
    /// performs no camera avoidance of its own.
    func drive(route: [Coordinate], profile: MovementProfile = .init()) {
        streamer?.stop()          // the old Task would otherwise keep streaming
        cancelHold()
        operation &+= 1
        if let first = route.first { simulatedPosition = first }

        let manager = self.manager
        let alerts = self.alerts
        let streamer = RouteStreamer { update in
            // The one seam: the manager owns recovery, so a dropped tunnel is repaired here.
            try await manager.setLocation(update.coordinate)
            // The heading is what makes the manager ignore cameras behind you; passing nil
            // here would silently disable that filter.
            await alerts?.update(position: update.coordinate, heading: update.bearing)
        }
        streamer.onUpdate = { [weak self] update in
            self?.simulatedPosition = update.coordinate
            self?.onProgress?(update)
        }
        streamer.onEnded = { [weak self] ending in
            // After arriving, keep holding the destination instead of letting the position go stale.
            if case .finished = ending, let end = self?.simulatedPosition { self?.startHold(at: end) }
            self?.onDriveEnded?(ending)
        }
        self.streamer = streamer
        streamer.start(polyline: route, profile: profile)
    }

    /// Exposure of the route currently streaming, for a progress readout.
    func exposureStatus() -> RouteExposureStatus? {
        guard let activeRoute else { return nil }
        return planner.previewExposure(of: activeRoute.polyline)
    }

    var isStreaming: Bool { streamer?.isRunning ?? false }

    func pause() { streamer?.pause() }
    func resume() { streamer?.resume() }

    func setMultiplier(_ m: Double) {
        streamer?.setMultiplier(m)
    }

    /// Stops the position stream but leaves the device session open. `stop()` tears everything
    /// down; this is what "end this drive" should call, so the session survives a re-plan.
    func stopStreaming() {
        // Ending a drive early leaves the device where it stopped, so keep holding that spot.
        if streamer?.isRunning == true, let here = simulatedPosition { startHold(at: here) }
        streamer?.stop()
        streamer = nil
        activeRoute = nil
    }

    /// Always call this when a trip ends — it clears the simulated position so every
    /// other app sees real GPS again.
    /// - Returns: whether the device confirmed that the simulated location was cleared.
    @discardableResult
    func stop() async -> Bool {
        cancelHold()
        operation &+= 1
        streamer?.stop()
        streamer = nil
        activeRoute = nil
        simulatedPosition = nil
        holdForTunnel = false
        keepAlive?.stop()
        keepAlive = nil
        // Leave `.ready` before the slow shutdown so a teleport tapped meanwhile is refused
        // instead of racing it.
        phase = .idle
        return await manager.stop()
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }
}
#endif
