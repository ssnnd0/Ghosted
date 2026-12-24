#if os(iOS)
import Foundation
// `NWConnection` is captured by `stateUpdateHandler` and by the timeout block in `probeLoopback`.
// Both closures are `@Sendable`, and Network.framework does not vended `NWConnection` as `Sendable`,
// so Swift 6 rejects the capture. `@preconcurrency` downgrades just that diagnostic: `NWConnection`
// really is documented as safe to `start`/`cancel` from any thread, which is all this file does.
@preconcurrency import Network
import Security
import GhostedCore

// MARK: - Errors

enum SpoofError: Error, LocalizedError, Equatable {
    case unsupportedOS(String)
    case pairingFileMissing
    case pairingRejected(String?)  // device was reset / re-trusted; the pairing file is stale
    case loopbackVPNDown(String)    // the String says which step failed and what the tunnel carried
    case developerModeOff
    case ddiMountFailed(String)     // includes "BadBuildManifest"-style mismatches
    case tunnelDropped(String)
    case cellularBlocksLoopback     // no Wi-Fi and mobile data on: iOS refuses its own services
    case backendNotLinked

    /// Terminal errors need the user to do something. Retrying them just burns battery.
    var isTerminal: Bool {
        switch self {
        case .loopbackVPNDown, .tunnelDropped, .cellularBlocksLoopback: return false
        default: return true
        }
    }

    var errorDescription: String? {
        switch self {
        case .unsupportedOS(let v): return v
        case .pairingFileMissing: return "No pairing file. Import one generated on a trusted computer."
        case .pairingRejected(let detail):
            return "The device rejected the pairing file (reset or re-trusted?). Generate a fresh one."
                + (detail.map { " [\($0)]" } ?? "")
        case .loopbackVPNDown(let detail):
            return "Can't reach the device's own services. Turn the loopback VPN on and stay on Wi-Fi. [\(detail)]"
        case .developerModeOff: return "Developer Mode is off (Settings → Privacy & Security → Developer Mode)."
        case .ddiMountFailed(let why):
            return "Couldn't set up the developer disk image: \(why) Ghosted downloads it by itself, so make sure " +
                   "you're online and tap Try again. If it keeps failing, restart the iPhone and try once more."
        case .tunnelDropped(let why): return "Developer tunnel dropped: \(why)"
        case .cellularBlocksLoopback:
            return "Wi-Fi is off and mobile data is on, so iOS refuses Ghosted's connection to the device. "
                 + "Turn mobile data off (the \"\(CellularAssist.dataOffShortcut)\" shortcut does it), or join any Wi-Fi."
        case .backendNotLinked:
            return "This is the wrong build of Ghosted: it has no device backend, so it can never connect. "
                 + "Delete it and install \"Ghosted native build (latest)\" from the project's GitHub releases "
                 + "(the Ghosted Setup app for Windows installs the right one)."
        }
    }
}

// MARK: - Backend contract

/// Everything the manager needs from the native layer. Implementations must translate native errors
/// into `SpoofError` so the manager can tell "retry" from "ask the user".
protocol DeveloperServicesBackend: Sendable {
    func loadPairing(_ data: Data) async throws
    func isDeveloperModeEnabled() async throws -> Bool
    func isDDIMounted() async throws -> Bool
    func mountDDI(from directory: URL) async throws
    /// Lockdown session → CoreDeviceProxy tunnel → RSD → DVT LocationSimulation channel.
    func openLocationChannel() async throws
    func setLocation(lat: Double, lon: Double) async throws
    func clearLocation() async throws
    /// Opens the heartbeat service. A device that is reached over the network (as it is through the
    /// loopback tunnel) expects a live heartbeat before it will serve other services.
    func openHeartbeat() async throws
    /// Answers the device's heartbeat. Blocks until it fails or the task is cancelled.
    func runHeartbeat() async throws
    func close() async

    /// iOS 27 refuses the classic lockdown connection from a network peer. A remote-pairing file
    /// (made by Ghosted Setup over USB) lets the backend open the tunnel another way. Returns
    /// whether the backend switched to that way; after a `true`, `openHeartbeat()` builds the
    /// tunnel. EXPERIMENTAL: never run against an iOS 27 phone.
    func enableRemotePairing(_ data: Data) async -> Bool

    /// Where the iOS 27 tunnel connects. `nil` goes back to the loopback VPN's address. The direct
    /// route points it at the local forwarder (127.0.0.1) instead.
    func useRemoteHost(_ host: String?) async
}

extension DeveloperServicesBackend {
    func enableRemotePairing(_ data: Data) async -> Bool { false }
    func useRemoteHost(_ host: String?) async {}
}

// MARK: - Pairing storage (Keychain — a pairing record grants developer-level control of the device)

enum PairingStore {
    private static let classicAccount = "device-pairing-record"
    private static let remoteAccount = "device-remote-pairing-record"

    private static func base(_ account: String = classicAccount) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Ghosted",
         kSecAttrAccount as String: account]
    }

    static func save(_ data: Data, account: String = classicAccount) throws {
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw SpoofError.pairingFileMissing }
    }

    /// Name of the file the Windows "Ghosted Setup" companion drops into Documents over USB.
    static let inboxFileName = "pairing.plist"

    /// If a pairing file was dropped into Documents (by Ghosted Setup, Finder or the Files app),
    /// validate it, move it into the Keychain and delete the plain copy. Returns true if one was imported.
    /// Name of the iOS 27 remote-pairing file that Ghosted Setup drops next to it.
    static let remoteInboxFileName = "rp_pairing.plist"

    /// Moves `rp_pairing.plist` from Documents into the Keychain, like the classic file. It is only
    /// checked to be a property-list dictionary here; the library validates the rest when it is used.
    @discardableResult
    static func importRemoteFromDocuments(_ documents: URL? = nil) -> Bool {
        let dir = documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let file = dir?.appendingPathComponent(remoteInboxFileName),
              let data = try? Data(contentsOf: file),
              (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any],
              (try? save(data, account: remoteAccount)) != nil else { return false }
        try? FileManager.default.removeItem(at: file)
        return true
    }

    /// Saves an iOS 27 remote-pairing file if it is a property-list dictionary.
    static func saveRemoteChecked(_ data: Data) -> Bool {
        guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else { return false }
        return (try? save(data, account: remoteAccount)) != nil
    }

    /// The iOS 27 remote-pairing file, if Ghosted Setup made one.
    static func loadRemote() -> Data? {
        PairingFolder.importNow()
        importRemoteFromDocuments()
        var q = base(remoteAccount)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return d
    }

    @discardableResult
    static func importFromDocuments(_ documents: URL? = nil) -> Bool {
        let dir = documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let file = dir?.appendingPathComponent(inboxFileName),
              let data = try? Data(contentsOf: file),
              (try? PairingFileCheck.validate(data)) != nil,
              (try? save(data)) != nil else { return false }
        try? FileManager.default.removeItem(at: file)
        return true
    }

    static func load() throws -> Data {
        PairingFolder.importNow()
        importFromDocuments()
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else {
            throw SpoofError.pairingFileMissing
        }
        return d
    }
}

// MARK: - Pairing folder (the user hands Ghosted a folder once; files in it are imported by themselves)

/// A folder the user chose in the Files picker, remembered with a bookmark. Whenever the pairing
/// files are needed, anything new in it is imported into the Keychain, so copying the files from the
/// computer into that folder is the whole job. The folder itself is only ever read, never changed.
enum PairingFolder {
    private static let key = "pairingFolderBookmark"

    struct Found: Equatable {
        var classic = false
        var remote = false
        var count: Int { (classic ? 1 : 0) + (remote ? 1 : 0) }
    }

    static var isSet: Bool { UserDefaults.standard.data(forKey: key) != nil }

    static func remember(_ folder: URL) throws {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        UserDefaults.standard.set(try folder.bookmarkData(), forKey: key)
    }

    static func forget() { UserDefaults.standard.removeObject(forKey: key) }

    static var displayName: String? {
        resolve()?.lastPathComponent
    }

    private static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: key) }
        return url
    }

    /// Imports whatever pairing files the folder holds. Cheap enough to call before every use.
    @discardableResult
    static func importNow() -> Found {
        var found = Found()
        guard let folder = resolve() else { return found }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return found }
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size > 0, size <= 1_000_000, let data = try? Data(contentsOf: file) else { continue }
            if file.lastPathComponent == PairingStore.remoteInboxFileName {
                if PairingStore.saveRemoteChecked(data) { found.remote = true }
            } else if ["plist", "mobiledevicepairing"].contains(file.pathExtension.lowercased()),
                      (try? PairingFileCheck.validate(data)) != nil,
                      (try? PairingStore.save(data)) != nil {
                found.classic = true
            }
        }
        return found
    }
}

// MARK: - Manager

actor LocalSpoofingManager {
    enum State: Equatable, Sendable {
        case idle, checkingNetwork, preparingDevice, mountingDDI, connecting, ready
        case recovering(attempt: Int)
        case failed(String)
    }

    struct Config: Sendable {
        /// Address the loopback VPN maps to this device. Verify against your VPN app / idevice provider setup.
        var loopbackHost = "10.7.0.1"
        /// lockdownd's port; used only as a reachability probe.
        var loopbackProbePort: UInt16 = 62078
        var ddiDirectory: URL
        /// Runs just before the disk image is mounted; the app uses it to download the image's files.
        var prepareDiskImage: (@Sendable () async throws -> Void)?
        /// What the loopback tunnel has carried so far; added to the "can't reach" error.
        var tunnelDiagnostics: (@Sendable () -> String)?
        var maxRecoveryAttempts = 6
        /// When set, `start()` fails fast with `.cellularBlocksLoopback` instead of waiting out the
        /// loopback timeout while Wi-Fi is off and mobile data is on.
        var detectCellularBlock = false
        /// Try the VPN-free route first (iOS 26.4+ with a remote-pairing file and a local interface).
        var directLink = false
    }

    let states: AsyncStream<State>
    private let stateSink: AsyncStream<State>.Continuation
    private let backend: DeveloperServicesBackend
    private let config: Config

    private var state: State = .idle { didSet { stateSink.yield(state) } }
    private var heartbeat: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let forwarder = LocalInterfaceForwarder()
    /// True while this session runs over the direct route instead of the loopback VPN.
    private var directActive = false
    /// Why the direct route was not used or failed, added to later errors.
    private var directNote = ""
    private var recoveryTask: Task<Void, Error>?
    private var lastPushed: Coordinate?
    /// What a plain connection to lockdownd did, measured once per session and added to connection errors.
    private var rawProbeResult: String?

    init(backend: DeveloperServicesBackend, config: Config) {
        self.backend = backend
        self.config = config
        let pair = AsyncStream.makeStream(of: State.self)
        self.states = pair.stream
        self.stateSink = pair.continuation
    }

    // MARK: Lifecycle

    /// Idempotent bring-up. Order matters: each step fails with a specific, actionable error.
    func start() async throws {
        do {
            try requireSupportedOS()
            state = .checkingNetwork
            try await backend.loadPairing(PairingStore.load())
            directActive = false
            directNote = ""
            if config.directLink { directActive = await tryDirectRoute() }
            if !directActive {
            if config.detectCellularBlock, CellularAssist.blocksLoopback(await networkSnapshot()) {
                throw SpoofError.cellularBlocksLoopback
            }
            try await waitForLoopback(timeout: 10)

            // Heartbeat first, and keep answering it while the rest comes up: the device drops other
            // service connections from a network peer that is not beating.
            do {
                do { try await backend.openHeartbeat() } catch SpoofError.tunnelDropped(let why) {
                    // iOS 27 closes the classic connection. If Ghosted Setup left a remote-pairing
                    // file, switch the backend to the tunnel that uses it and go again.
                    guard let remote = PairingStore.loadRemote() else {
                        throw SpoofError.tunnelDropped(
                            "\(why) | iOS 27 route not tried: no rp_pairing.plist on this iPhone (run Ghosted Setup again, then choose its folder)")
                    }
                    guard await backend.enableRemotePairing(remote) else { throw SpoofError.tunnelDropped(why) }
                    do { try await backend.openHeartbeat() } catch SpoofError.tunnelDropped(let again) {
                        throw SpoofError.tunnelDropped("\(why) | iOS 27 route also failed: \(again)")
                    }
                }
            } catch SpoofError.tunnelDropped(let why) {
                // Say what the tunnel carried, so a screenshot shows whether the service port was reached.
                // Other errors (a rejected pairing file, say) keep their own, more specific message.
                let probe = await rawProbeSummary()
                throw SpoofError.tunnelDropped(
                    "\(why) [\(config.tunnelDiagnostics?() ?? "no tunnel info")] [plain probe: \(probe)]"
                    + (directNote.isEmpty ? "" : " [direct route: \(directNote)]"))
            }
            }
            beginHeartbeat()

            // Developer Mode is a system setting that a sideloaded app already needs, so it is not
            // checked here; if it were off, opening the location channel fails with its own error.
            state = .preparingDevice
            let mounted = try await backend.isDDIMounted()
            if !mounted {
                state = .mountingDDI
                if let prepare = config.prepareDiskImage {
                    do { try await prepare() } catch {
                        throw SpoofError.ddiMountFailed((error as? LocalizedError)?.errorDescription ?? "\(error)")
                    }
                }
                try await backend.mountDDI(from: config.ddiDirectory)
            }

            state = .connecting
            try await backend.openLocationChannel()
            beginPathMonitor()
            state = .ready
        } catch {
            heartbeat?.cancel(); heartbeat = nil
            state = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
            throw error
        }
    }

    /// Always call this when a trip ends. Clears the fake location so every app sees real GPS again.
    /// - Returns: whether the device confirmed that the simulated location was cleared. The
    ///   session is torn down either way; a `false` means the phone may still report the old
    ///   simulated position until it is reconnected or restarted.
    @discardableResult
    func stop() async -> Bool {
        forwarder.stop(); directActive = false
        heartbeat?.cancel(); heartbeat = nil
        pathMonitor?.cancel(); pathMonitor = nil
        var cleared = true
        do { try await backend.clearLocation() } catch { cleared = false }
        await backend.close()
        lastPushed = nil
        state = .idle
        return cleared
    }

    // MARK: Pushing locations

    /// Called once per tick by `RouteStreamer`. One transparent recovery attempt per failure.
    func setLocation(_ c: Coordinate) async throws {
        lastPushed = c
        do {
            try await backend.setLocation(lat: c.latitude, lon: c.longitude)
        } catch let e as SpoofError where e.isTerminal {
            state = .failed(e.errorDescription ?? "")
            throw e
        } catch {
            try await recover()
            try await backend.setLocation(lat: c.latitude, lon: c.longitude)
        }
    }

    // MARK: Recovery

    /// Concurrent callers share one recovery run.
    private func recover() async throws {
        if let running = recoveryTask { return try await running.value }
        let t = Task { try await self.runRecovery() }
        recoveryTask = t
        defer { recoveryTask = nil }
        try await t.value
    }

    private func runRecovery() async throws {
        heartbeat?.cancel()
        await backend.close()
        var delay = 1.0
        for attempt in 1...config.maxRecoveryAttempts {
            state = .recovering(attempt: attempt)
            do {
                if directActive { try await refreshDirectRoute() } else { try await waitForLoopback(timeout: 5) }
                try await backend.openHeartbeat()
                try await backend.openLocationChannel()
                if let c = lastPushed { try await backend.setLocation(lat: c.latitude, lon: c.longitude) }
                beginHeartbeat()
                state = .ready
                return
            } catch let e as SpoofError where e.isTerminal {
                state = .failed(e.errorDescription ?? "")
                throw e
            } catch {
                try await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 15)                       // 1, 2, 4, 8, 15, 15 …
            }
        }
        let e = SpoofError.tunnelDropped("gave up after \(config.maxRecoveryAttempts) attempts")
        state = .failed(e.errorDescription ?? "")
        throw e
    }

    private func beginHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            guard let self else { return }
            do { try await self.backend.runHeartbeat() }
            catch is CancellationError { return }
            catch { await self.heartbeatFailed() }
        }
    }

    private func heartbeatFailed() async {
        // Before the session is ready, start() reports the failure itself; recovering here would race it.
        guard state == .ready else { return }
        try? await recover()
    }

    /// Wi-Fi roaming, VPN toggles and airplane-mode flaps all show up as path changes; verify and repair proactively
    /// instead of waiting for the next `setLocation` to fail.
    private func beginPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { await self?.networkChanged() }
        }
        monitor.start(queue: DispatchQueue(label: "ghosted.path"))
        pathMonitor = monitor
    }

    private func networkChanged() async {
        guard state == .ready else { return }
        // The direct route has no VPN address to probe; a changed interface surfaces as a tunnel drop.
        if directActive { return }
        let reachable = await probeLoopback(timeout: 2).reached
        if !reachable { try? await recover() }
    }

    // MARK: Direct route

    /// Opens the iOS 27 tunnel through the local forwarder, with no VPN app. Returns false (and
    /// leaves `directNote` saying why) when it cannot, so the caller falls back to the VPN route.
    private func tryDirectRoute() async -> Bool {
        guard let remote = PairingStore.loadRemote() else {
            directNote = "no rp_pairing.plist on this iPhone"
            return false
        }
        guard let via = DirectLink.pick(from: LocalInterfaceForwarder.interfaces()) else {
            directNote = DirectLink.noInterfaceAdvice
            return false
        }
        do {
            try forwarder.start(via: via, port: DirectLink.tunnelPort)
            await backend.useRemoteHost("127.0.0.1")
            guard await backend.enableRemotePairing(remote) else {
                throw SpoofError.tunnelDropped("the device backend has no iOS 27 route")
            }
            try await backend.openHeartbeat()
            return true
        } catch {
            let detail = forwarder.diagnostics
            directNote = ((error as? LocalizedError)?.errorDescription ?? "\(error)")
                + (detail.isEmpty ? "" : " (\(detail))")
            forwarder.stop()
            await backend.close()
            await backend.useRemoteHost(nil)
            return false
        }
    }

    /// Before a repair on the direct route: make sure an interface still exists and the forwarder runs.
    private func refreshDirectRoute() async throws {
        guard let via = DirectLink.pick(from: LocalInterfaceForwarder.interfaces()) else {
            throw SpoofError.tunnelDropped(DirectLink.noInterfaceAdvice)
        }
        try forwarder.start(via: via, port: DirectLink.tunnelPort)
    }

    // MARK: Helpers

    private func requireSupportedOS() throws {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion < 17 || (v.majorVersion == 17 && v.minorVersion < 4) {
            throw SpoofError.unsupportedOS(
                "This backend needs iOS 17.4+ (found \(v.majorVersion).\(v.minorVersion)). " +
                "Older versions use the legacy lockdown path, which is not implemented here.")
        }
    }

    /// Forgets the cached probe, so a new Connect session measures the connection as it is now.
    func resetDiagnostics() {
        rawProbeResult = nil
    }

    /// Talks to lockdownd without the device library, once, in the two ways the library might: the
    /// 4-byte length and the message in one write, and in two writes. If the phone answers one and not
    /// the other, the library's framing is the problem; if it closes both, the phone is refusing the connection.
    private func rawProbeSummary() async -> String {
        if let rawProbeResult { return rawProbeResult }
        let host = config.loopbackHost, port = config.loopbackProbePort
        let one = await LockdownRawProbe.run(host: host, port: port, split: false)
        let two = await LockdownRawProbe.run(host: host, port: port, split: true)
        let text = "one write: \(one); two writes: \(two) (measured at the first failure of this Connect)"
        rawProbeResult = text
        return text
    }

    private func waitForLoopback(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var lastProbe = "no probe ran"
        while Date() < deadline {
            let result = await probeLoopback(timeout: 2)
            if result.reached { return }
            lastProbe = result.detail
            try await Task.sleep(for: .milliseconds(500))
        }
        let tunnel = config.tunnelDiagnostics?() ?? "no tunnel info"
        let wifi = await wifiState()
        throw SpoofError.loopbackVPNDown(
            "TCP to \(config.loopbackHost):\(config.loopbackProbePort) — \(lastProbe); \(tunnel); \(wifi)")
    }

    /// Which of Wi-Fi and cellular the phone has up right now.
    private nonisolated func networkSnapshot() async -> CellularAssist.Network {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "ghosted.snapshot"))
        try? await Task.sleep(for: .milliseconds(300))
        let path = monitor.currentPath
        monitor.cancel()
        return .init(wifi: path.usesInterfaceType(.wifi), cellular: path.usesInterfaceType(.cellular))
    }

    /// Whether the phone is on Wi-Fi right now. The device's own services are only reachable through the
    /// loopback tunnel while Wi-Fi is up, so the failure message says which it is instead of guessing.
    private nonisolated func wifiState() async -> String {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "ghosted.wifi"))
        try? await Task.sleep(for: .milliseconds(300))
        let onWiFi = monitor.currentPath.usesInterfaceType(.wifi)
        monitor.cancel()
        return onWiFi ? "Wi-Fi: connected" : "Wi-Fi: NOT connected (turn Wi-Fi on; no internet needed)"
    }

    /// TCP connect to the loopback address. With the VPN off this just times out.
    private nonisolated func probeLoopback(timeout: TimeInterval) async -> (reached: Bool, detail: String) {
        await withCheckedContinuation { (cont: CheckedContinuation<(reached: Bool, detail: String), Never>) in
            let lastState = StateNote()
            let once = Once()
            let conn = NWConnection(host: NWEndpoint.Host(config.loopbackHost),
                                    port: NWEndpoint.Port(rawValue: config.loopbackProbePort)!,
                                    using: .tcp)
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    once.run { cont.resume(returning: (true, "connected")) }
                    conn.cancel()
                case .failed(let error):
                    once.run { cont.resume(returning: (false, "connection failed: \(error)")) }
                case .cancelled:
                    once.run { cont.resume(returning: (false, lastState.text)) }
                case .waiting:
                    lastState.text = "waiting (no route yet)"      // the timeout decides
                case .preparing:
                    lastState.text = "preparing (SYN sent, no answer)"
                default:
                    break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.run { cont.resume(returning: (false, "timed out after \(Int(timeout))s, last state: \(lastState.text)")) }
                conn.cancel()
            }
        }
    }
}

/// One plain QueryType request to lockdownd over the loopback tunnel, using only Network.framework.
/// It reports exactly what the phone did, so a screenshot says whether the phone answers, closes the
/// connection, or resets it, independent of the device library.
enum LockdownRawProbe {
    static func run(host: String, port: UInt16, split: Bool, timeout: TimeInterval = 3) async -> String {
        let body: Data = (try? PropertyListSerialization.data(
            fromPropertyList: ["Label": "Ghosted", "Request": "QueryType"], format: .xml, options: 0)) ?? Data()
        let count = UInt32(body.count)
        let header = Data([UInt8(truncatingIfNeeded: count >> 24), UInt8(truncatingIfNeeded: count >> 16),
                           UInt8(truncatingIfNeeded: count >> 8), UInt8(truncatingIfNeeded: count)])

        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let log = ProbeLog()
            let once = Once()
            let finish: @Sendable (String) -> Void = { note in
                log.add(note)
                once.run { cont.resume(returning: log.text) }
            }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    log.add("connected")
                    let sendBody: @Sendable () -> Void = {
                        conn.send(content: body, completion: .contentProcessed { error in
                            if let error { finish("send of \(body.count)B failed: \(error)") }
                        })
                    }
                    if split {
                        conn.send(content: header, isComplete: false, completion: .contentProcessed { error in
                            if let error { finish("send of 4B failed: \(error)") } else { sendBody() }
                        })
                    } else {
                        conn.send(content: header + body, isComplete: false, completion: .contentProcessed { error in
                            if let error { finish("send failed: \(error)") }
                        })
                    }
                    // A reply is a 4-byte length and then that many bytes, and TCP may deliver it in
                    // pieces, so keep reading until the whole frame has arrived.
                    let received = ProbeBuffer()
                    @Sendable func readMore() {
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                            if let data, !data.isEmpty { received.append(data) }
                            let have = received.data
                            if have.count >= 4 {
                                let want = have.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                                if have.count >= 4 + want {
                                    let reply = (try? PropertyListSerialization.propertyList(
                                        from: have.dropFirst(4).prefix(want), options: [], format: nil)) as? [String: Any]
                                    let type = (reply?["Type"] as? String) ?? (reply?["Error"] as? String) ?? "unreadable"
                                    finish("answered with a full \(have.count)B reply (\(type))")
                                    return
                                }
                            }
                            if let error {
                                finish("reset or failed after \(have.count)B: \(error)")
                            } else if isComplete {
                                finish(have.isEmpty ? "closed by the phone with no reply"
                                                    : "closed by the phone after a partial reply of \(have.count)B")
                            } else {
                                readMore()
                            }
                        }
                    }
                    readMore()
                case .failed(let error):
                    finish("connection failed: \(error)")
                case .waiting:
                    log.add("waiting for a route")
                default:
                    break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish("no reply in \(Int(timeout))s")
                conn.cancel()
            }
        }
    }
}

/// Bytes a probe has read so far.
private final class ProbeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ more: Data) { lock.lock(); bytes.append(more); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
}

/// Notes a probe collects, joined with commas.
private final class ProbeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String] = []
    func add(_ note: String) { lock.lock(); parts.append(note); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return parts.joined(separator: ", ") }
}

/// The probe connection's latest state, for the failure message.
private final class StateNote: @unchecked Sendable {
    private let lock = NSLock()
    private var value = "not started"
    var text: String {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Runs a closure at most once (continuations must be resumed exactly once).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    /// `body` runs *outside* the lock. It resumes a `CheckedContinuation`, and the resumed task
    /// can run on this very thread — if the lock were still held, a re-entrant call would
    /// self-deadlock on this non-recursive lock.
    func run(_ body: () -> Void) {
        lock.lock()
        let alreadyFired = fired
        fired = true
        lock.unlock()
        if !alreadyFired { body() }
    }
}
#endif
