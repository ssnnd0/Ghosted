// The real device backend, built on jkcoxson/idevice (the library StikDebug uses).
//
// ==========================================================================================
// STATUS: type-checked against the real idevice.h; NOT built for iOS, NOT run on a device.
// ==========================================================================================
// Verified, on Linux with Swift 6.0.3 and idevice commit 49e9584:
//   - this file type-checks under Swift 6 strict concurrency against the library's real,
//     generated header (Tools/idevice-abi/typecheck-backend.sh), so every C call has the right
//     argument and return types; a deliberately wrong argument type is rejected;
//   - the C ownership rules below match the library's sources and example;
//   - a pairing file of the right shape is accepted and a refused connection returns error
//     code 1, which `NativeFailure` maps to "unreachable" (Tools/idevice-abi/check.sh).
// Not verified: building against the iOS SDK, linking the iOS static library, the tunnel chain,
// and anything involving a real iPhone. The "Build iOS App with native backend" workflow does
// the first two; the rest needs a device.
//
// The file is gated on `canImport(IDevice)`. Until the `IDevice` XCFramework is linked into the
// app target it compiles to nothing and `SpoofingSession` keeps using the refusing
// `IdeviceBackend`. See XCODE.md for how to build and link the framework.
//
// ## The call chain (iOS 17.4+, entirely on-device)
//
//   pairing bytes ─► idevice_pairing_file_from_bytes
//                 ─► idevice_tcp_provider_new            consumes the pairing file
//                 ─► core_device_proxy_connect
//                 ─► core_device_proxy_get_server_rsd_port
//                 ─► core_device_proxy_create_tcp_adapter  CONSUMES the proxy handle
//                 ─► adapter_connect(rsdPort)              yields a stream
//                 ─► rsd_handshake_new                     CONSUMES the stream
//                 ─► remote_server_connect_rsd(adapter, handshake)
//                 ─► location_simulation_new(server)       borrows the server
//                 ─► location_simulation_set / _clear
//
// Teardown must run in the reverse order: simulation, server, handshake, adapter.
//
// ## Threading
//
// The C API blocks and its handles are not thread safe ("any stream allocated must be used in the
// same thread as the adapter"). All location-channel calls therefore run on one `ThreadExecutor`
// thread. The heartbeat blocks for seconds at a time, so it gets its own executor and its own
// connection; otherwise it would stall the 1 Hz location pushes.

#if os(iOS) && canImport(IDevice)
import Foundation
import IDevice
import GhostedCore

// MARK: - Native error

struct NativeCallError: Error, Sendable, CustomStringConvertible {
    let operation: String
    let code: Int32
    let message: String

    var description: String { "\(operation) failed (code \(code)): \(message)" }
}

/// PIN handed to the library's pair-setup fallback on the iOS 27 route. The library never frees it.
private nonisolated(unsafe) let remotePairingPIN: UnsafeMutablePointer<CChar> = strdup("000000")!

// MARK: - Session (thread-confined)

/// Owns every C handle. Each method must be called from the executor that owns this session;
/// the class is `@unchecked Sendable` only so closures that capture it can be handed to
/// `ThreadExecutor.run`. Nothing here is safe to call concurrently.
final class NativeSession: @unchecked Sendable {
    private let host: String
    private let pairing: Data

    // Location channel. Freed in reverse order of creation by `closeChannel()`.
    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var simulation: OpaquePointer?

    /// iOS 27 route (EXPERIMENTAL, never run on a phone): the remote-pairing file made over USB by
    /// Ghosted Setup. When set, the tunnel comes from `tunnel_create_rppairing` instead of
    /// CoreDeviceProxy, and the classic lockdown services are not used at all.
    var remotePairing: Data?
    private static let remoteTunnelPort: UInt16 = 49152

    // Heartbeat connection (a separate lockdown connection, driven from its own thread).
    private var heartbeatClient: OpaquePointer?
    private var heartbeatInterval: UInt64 = 15

    init(host: String, pairing: Data) {
        self.host = host
        self.pairing = pairing
    }

    deinit {
        closeChannel()
        closeHeartbeat()
    }

    // MARK: Helpers

    /// Frees the error (which owns its message) after copying what is needed. Returns normally
    /// for a null error, which is how this library spells success.
    private static func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?,
                              _ operation: String) throws {
        guard let error else { return }
        let code = error.pointee.code
        let message = error.pointee.message.map { String(cString: $0) } ?? "no message"
        idevice_error_free(error)
        throw NativeCallError(operation: operation, code: code, message: message)
    }

    private static func serialize(_ file: OpaquePointer?, _ bytes: inout UnsafeMutablePointer<UInt8>?,
                                  _ count: inout UInt) -> Bool {
        guard let error = rp_pairing_file_to_bytes(file, &bytes, &count) else { return true }
        idevice_error_free(error)
        return false
    }

    private func parsePairing() throws -> OpaquePointer {
        var handle: OpaquePointer?
        try pairing.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            try Self.check(idevice_pairing_file_from_bytes(bytes.baseAddress, UInt(bytes.count), &handle),
                           "Read pairing file")
        }
        guard let handle else {
            throw NativeCallError(operation: "Read pairing file", code: -1, message: "no handle returned")
        }
        return handle
    }

    /// A provider pointing at the device's loopback-VPN address. Each service connection gets its
    /// own provider because `idevice_tcp_provider_new` consumes the pairing file it is given.
    private func makeProvider(label: String) throws -> OpaquePointer {
        let pairingHandle = try parsePairing()

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(LOCKDOWN_PORT).bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            idevice_pairing_file_free(pairingHandle)
            throw NativeCallError(operation: "Create provider", code: -1,
                                  message: "\(host) is not an IPv4 address")
        }

        var provider: OpaquePointer?
        do {
            try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                    try Self.check(idevice_tcp_provider_new(sockAddress, pairingHandle, label, &provider),
                                   "Create provider")
                }
            }
        } catch {
            // The pairing file is only consumed once argument validation has passed, and every
            // failure in this function happens before that point.
            idevice_pairing_file_free(pairingHandle)
            throw error
        }
        guard let provider else {
            throw NativeCallError(operation: "Create provider", code: -1, message: "no handle returned")
        }
        return provider
    }

    // MARK: Checks

    func validatePairing() throws {
        let handle = try parsePairing()
        idevice_pairing_file_free(handle)
    }

    func developerModeEnabled() throws -> Bool {
        let provider = try makeProvider(label: "Ghosted")
        defer { idevice_provider_free(provider) }

        var mounter: OpaquePointer?
        try Self.check(image_mounter_connect(provider, &mounter), "Connect to image mounter")
        defer { image_mounter_free(mounter) }

        var status: Int32 = 0
        try Self.check(image_mounter_query_developer_mode_status(mounter, &status), "Query Developer Mode")
        return status != 0
    }

    func ddiMounted() throws -> Bool {
        var mounter: OpaquePointer?
        if remotePairing != nil {
            try Self.check(image_mounter_connect_rsd(adapter, handshake, &mounter),
                           "Connect to image mounter (iOS 27 tunnel)")
        } else {
            let provider = try makeProvider(label: "Ghosted")
            defer { idevice_provider_free(provider) }
            try Self.check(image_mounter_connect(provider, &mounter), "Connect to image mounter")
        }
        defer { image_mounter_free(mounter) }

        // `devices_len` is a C `size_t` (Swift `Int`); `idevice_plist_array_free` takes `uintptr_t`.
        var devices: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
        var count: Int = 0
        try Self.check(image_mounter_copy_devices(mounter, &devices, &count), "List mounted images")
        defer { idevice_plist_array_free(devices, UInt(count)) }
        return count > 0
    }

    // MARK: Mounting

    /// The device's ECID, which the personalized-image mount needs for its signing request.
    private func uniqueChipID() throws -> UInt64 {
        var lockdown: OpaquePointer?
        if remotePairing != nil {
            // iOS 27 route: lockdownd through the tunnel instead of a direct connection.
            try Self.check(lockdownd_connect_rsd(adapter, handshake, &lockdown),
                           "Connect to lockdownd (iOS 27 tunnel)")
        } else {
            let provider = try makeProvider(label: "Ghosted")
            defer { idevice_provider_free(provider) }
            try Self.check(lockdownd_connect(provider, &lockdown), "Connect to lockdownd")
        }
        defer { lockdownd_client_free(lockdown) }

        func read() throws -> UInt64 {
            var node: UnsafeMutableRawPointer?
            try Self.check(lockdownd_get_value(lockdown, "UniqueChipID", nil, &node), "Read UniqueChipID")
            defer { plist_free(node) }
            var value: UInt64 = 0
            plist_get_uint_val(node, &value)
            guard value != 0 else {
                throw NativeCallError(operation: "Read UniqueChipID", code: -1, message: "device returned no chip ID")
            }
            return value
        }

        if remotePairing != nil, let value = try? read() { return value }   // the tunnel may not need a session
        let pairingHandle = try parsePairing()
        defer { idevice_pairing_file_free(pairingHandle) }
        try Self.check(lockdownd_start_session(lockdown, pairingHandle), "Start lockdown session")
        return try read()
    }

    /// Mounts a personalized DDI. This asks Apple's signing servers to personalize the image for
    /// this device (the library's `tss` feature), so the phone needs internet access for it.
    func mountDDI(from directory: URL) throws {
        let image = try Data(contentsOf: directory.appendingPathComponent("Image.dmg"),
                             options: .mappedIfSafe)
        let trustCache = try Data(contentsOf: directory.appendingPathComponent("Image.dmg.trustcache"))
        let manifest = try Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist"))
        let chipID = try uniqueChipID()

        if remotePairing != nil {
            // iOS 27 route (EXPERIMENTAL): same mount, but over the tunnel's RSD connection.
            var mounter: OpaquePointer?
            try Self.check(image_mounter_connect_rsd(adapter, handshake, &mounter),
                           "Connect to image mounter (iOS 27 tunnel)")
            defer { image_mounter_free(mounter) }
            try image.withUnsafeBytes { imageBytes in
                try trustCache.withUnsafeBytes { trustBytes in
                    try manifest.withUnsafeBytes { manifestBytes in
                        try Self.check(
                            image_mounter_mount_personalized_rsd(
                                mounter, adapter, handshake,
                                imageBytes.bindMemory(to: UInt8.self).baseAddress, imageBytes.count,
                                trustBytes.bindMemory(to: UInt8.self).baseAddress, trustBytes.count,
                                manifestBytes.bindMemory(to: UInt8.self).baseAddress, manifestBytes.count,
                                nil, chipID),
                            "Mount developer disk image (iOS 27 tunnel)")
                    }
                }
            }
            return
        }

        let provider = try makeProvider(label: "Ghosted")
        defer { idevice_provider_free(provider) }

        var mounter: OpaquePointer?
        try Self.check(image_mounter_connect(provider, &mounter), "Connect to image mounter")
        defer { image_mounter_free(mounter) }

        try image.withUnsafeBytes { imageBytes in
            try trustCache.withUnsafeBytes { trustBytes in
                try manifest.withUnsafeBytes { manifestBytes in
                    try Self.check(
                        image_mounter_mount_personalized(
                            mounter, provider,
                            // Lengths are C `size_t`, which Swift imports as `Int`.
                            imageBytes.bindMemory(to: UInt8.self).baseAddress, imageBytes.count,
                            trustBytes.bindMemory(to: UInt8.self).baseAddress, trustBytes.count,
                            manifestBytes.bindMemory(to: UInt8.self).baseAddress, manifestBytes.count,
                            nil, chipID),
                        "Mount developer disk image")
                }
            }
        }
    }

    // MARK: Location channel

    /// iOS 27 route: pair-verify over RPPairing and open the tunnel. Must run on the control thread,
    /// like every other call that touches the adapter.
    func openRemoteTunnel() throws {
        guard let remotePairing else {
            throw NativeCallError(operation: "iOS 27 tunnel", code: -1, message: "no remote pairing file")
        }
        closeChannel()

        var file: OpaquePointer?
        try remotePairing.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            try Self.check(rp_pairing_file_from_bytes(bytes.baseAddress, UInt(bytes.count), &file),
                           "Read remote pairing file")
        }
        defer { rp_pairing_file_free(file) }   // borrowed by the call below, never consumed

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Self.remoteTunnelPort.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw NativeCallError(operation: "iOS 27 tunnel", code: -1, message: "\(host) is not an IPv4 address")
        }

        // Same name Ghosted Setup presented when it made the file.
        let hostname = "Ghosted Setup"
        do {
            try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                    try Self.check(
                        tunnel_create_rppairing(sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size),
                                                hostname, file,
                                                // If the phone no longer recognises the file, the library falls
                                                // back to a fresh pair-setup on the same connection and asks for
                                                // a PIN. 000000 is what the library uses for iOS over USB.
                                                { _ in UnsafePointer(remotePairingPIN) }, nil,
                                                &adapter, &handshake),
                        "Open iOS 27 tunnel")
                }
            }
        } catch {
            closeChannel()
            throw error
        }
        saveUpdatedRemotePairing(file)
    }

    /// The library updates the file in place when it had to pair again; keep that version, or the
    /// next connection would start from the stale one.
    private func saveUpdatedRemotePairing(_ file: OpaquePointer?) {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        guard Self.serialize(file, &bytes, &count) else { return }
        defer { idevice_data_free(bytes, count) }
        guard let bytes else { return }
        let data = Data(bytes: bytes, count: Int(count))
        if data != remotePairing, PairingStore.saveRemoteChecked(data) { remotePairing = data }
    }

    func openChannel() throws {
        if remotePairing != nil {
            // The tunnel already exists (`openRemoteTunnel`); only the location service is left.
            guard adapter != nil, handshake != nil else {
                throw NativeCallError(operation: "Open remote server", code: 19, message: "iOS 27 tunnel is not open")
            }
            do {
                if let simulation { location_simulation_free(simulation) }
                simulation = nil
                if let server { remote_server_free(server) }
                server = nil
                try Self.check(remote_server_connect_rsd(adapter, handshake, &server), "Open remote server")
                try Self.check(location_simulation_new(server, &simulation), "Open location simulation")
            } catch {
                closeChannel()
                throw error
            }
            return
        }
        closeChannel()
        do {
            let provider = try makeProvider(label: "Ghosted")
            defer { idevice_provider_free(provider) }

            var proxy: OpaquePointer?
            try Self.check(core_device_proxy_connect(provider, &proxy), "Connect to CoreDeviceProxy")

            var rsdPort: UInt16 = 0
            let portError = core_device_proxy_get_server_rsd_port(proxy, &rsdPort)
            if portError != nil {
                core_device_proxy_free(proxy)
                try Self.check(portError, "Read RSD port")
            }

            // Consumes `proxy` whether it succeeds or fails; it must not be freed after this.
            let adapterError = core_device_proxy_create_tcp_adapter(proxy, &adapter)
            try Self.check(adapterError, "Create tunnel adapter")

            var stream: OpaquePointer?
            try Self.check(adapter_connect(adapter, rsdPort, &stream), "Connect to RSD")

            // Consumes `stream` whether it succeeds or fails.
            try Self.check(rsd_handshake_new(stream, &handshake), "RSD handshake")
            try Self.check(remote_server_connect_rsd(adapter, handshake, &server), "Open remote server")
            try Self.check(location_simulation_new(server, &simulation), "Open location simulation")
        } catch {
            closeChannel()
            throw error
        }
    }

    func setLocation(lat: Double, lon: Double) throws {
        guard let simulation else {
            throw NativeCallError(operation: "Set location", code: 19, message: "location channel is not open")
        }
        try Self.check(location_simulation_set(simulation, lat, lon), "Set location")
    }

    func clearLocation() throws {
        guard let simulation else { return }
        try Self.check(location_simulation_clear(simulation), "Clear location")
    }

    func closeChannel() {
        if let simulation { location_simulation_free(simulation) }
        simulation = nil
        if let server { remote_server_free(server) }
        server = nil
        if let handshake { rsd_handshake_free(handshake) }
        handshake = nil
        if let adapter { adapter_free(adapter) }
        adapter = nil
    }

    // MARK: Heartbeat

    /// Connects to lockdownd, starts a session with the pairing record and reads the iOS version.
    /// Each stage has its own error text.
    private func verifyLockdownSession() throws {
        let provider = try makeProvider(label: "GhostedLockdown")
        defer { idevice_provider_free(provider) }

        var lockdown: OpaquePointer?
        try Self.check(lockdownd_connect(provider, &lockdown), "Connect to lockdownd (stage 1 of 3)")
        defer { lockdownd_client_free(lockdown) }

        let pairingHandle = try parsePairing()
        defer { idevice_pairing_file_free(pairingHandle) }
        try Self.check(lockdownd_start_session(lockdown, pairingHandle),
                       "Start secure session with the pairing file (stage 2 of 3)")

        var node: UnsafeMutableRawPointer?
        try Self.check(lockdownd_get_value(lockdown, "ProductVersion", nil, &node),
                       "Read iOS version over the session (stage 3 of 3)")
        plist_free(node)
    }

    func openHeartbeat() throws {
        closeHeartbeat()
        // Check the pairing record against the phone first, one stage at a time, so a failure
        // says whether the connection, the secure session or the heartbeat service is the problem.
        try verifyLockdownSession()

        let provider = try makeProvider(label: "GhostedHeartbeat")
        defer { idevice_provider_free(provider) }

        var client: OpaquePointer?
        try Self.check(heartbeat_connect(provider, &client), "Start heartbeat service")
        heartbeatClient = client
        heartbeatInterval = 15
    }

    /// One marco/polo round. Blocks until the device's next marco, up to the current interval.
    func beat() throws {
        guard let heartbeatClient else {
            throw NativeCallError(operation: "Heartbeat", code: 19, message: "heartbeat is not connected")
        }
        var next: UInt64 = 0
        try Self.check(heartbeat_get_marco(heartbeatClient, heartbeatInterval, &next), "Wait for heartbeat")
        if next > 0 { heartbeatInterval = next }
        try Self.check(heartbeat_send_polo(heartbeatClient), "Answer heartbeat")
    }

    func closeHeartbeat() {
        if let heartbeatClient { heartbeat_client_free(heartbeatClient) }
        heartbeatClient = nil
    }
}

// MARK: - Backend

actor IdeviceNativeBackend: DeveloperServicesBackend {
    private enum Phase { case query, mount, channel, stream, heartbeat }

    /// Address the loopback VPN gives this device. The library's own heartbeat example uses
    /// 10.7.0.2 while `LocalSpoofingManager.Config` defaults to 10.7.0.1; which is right depends
    /// on the VPN app in use, so it is passed in rather than assumed.
    private let host: String
    private let control = ThreadExecutor(name: "ghosted.idevice.control")
    private let heartbeatExecutor = ThreadExecutor(name: "ghosted.idevice.heartbeat")
    private var session: NativeSession?
    private var channelOpen = false
    private var remoteMode = false

    init(host: String) { self.host = host }

    deinit {
        control.shutdown()
        heartbeatExecutor.shutdown()
    }

    // MARK: Error translation

    /// Turns a native failure into the `SpoofError` the manager knows how to act on. Terminal
    /// errors (user must act) stay terminal; transport failures stay retryable.
    private func translate(_ error: Error, _ phase: Phase) -> Error {
        guard let native = error as? NativeCallError else { return error }
        switch NativeFailure.classify(code: native.code) {
        case .pairingRejected:  return SpoofError.pairingRejected(native.description)
        case .developerModeOff: return SpoofError.developerModeOff
        case .deviceLocked:     return SpoofError.tunnelDropped("The device is locked. Unlock it and try again.")
        case .unreachable:
            return phase == .query || phase == .mount
                ? SpoofError.loopbackVPNDown("\(host) answered the probe but the device library could not reach it: "
                                            + "\(native.description) (while \(phase))")
                : SpoofError.tunnelDropped(native.description)
        case .other:
            return phase == .mount
                ? SpoofError.ddiMountFailed(native.description)
                : SpoofError.tunnelDropped(native.description)
        @unknown default:
            // GhostedCore is built for distribution, so the compiler requires this.
            return phase == .mount
                ? SpoofError.ddiMountFailed(native.description)
                : SpoofError.tunnelDropped(native.description)
        }
    }

    private func perform<T: Sendable>(_ phase: Phase,
                                      on executor: ThreadExecutor? = nil,
                                      _ body: @escaping @Sendable (NativeSession) throws -> T) async throws -> T {
        guard let session else { throw SpoofError.pairingFileMissing }
        do {
            return try await (executor ?? control).run { try body(session) }
        } catch {
            throw translate(error, phase)
        }
    }

    // MARK: DeveloperServicesBackend

    func loadPairing(_ data: Data) async throws {
        guard !data.isEmpty else { throw SpoofError.pairingFileMissing }
        await close()
        remoteMode = false
        session = NativeSession(host: host, pairing: data)
        // Parsing here means a corrupt file fails now, with the right message, instead of
        // surfacing later as a generic network error.
        do {
            try await perform(.query) { try $0.validatePairing() }
        } catch {
            session = nil
            throw SpoofError.pairingRejected(nil)
        }
    }

    func isDeveloperModeEnabled() async throws -> Bool {
        try await perform(.query) { try $0.developerModeEnabled() }
    }

    func isDDIMounted() async throws -> Bool {
        try await perform(.query) { try $0.ddiMounted() }
    }

    func mountDDI(from directory: URL) async throws {
        do {
            try await perform(.mount) { try $0.mountDDI(from: directory) }
        } catch let error as CocoaError {
            // A missing or unreadable file in the DDI folder. Name the folder, not Cocoa's code.
            throw SpoofError.ddiMountFailed(
                "Could not read the downloaded disk image (\(error.localizedDescription)).")
        }
    }

    func openLocationChannel() async throws {
        try await perform(.channel) { try $0.openChannel() }
        channelOpen = true
    }

    func setLocation(lat: Double, lon: Double) async throws {
        guard channelOpen else {
            throw SpoofError.tunnelDropped("location channel closed before setLocation")
        }
        try await perform(.stream) { try $0.setLocation(lat: lat, lon: lon) }
    }

    func clearLocation() async throws {
        guard channelOpen else { return }
        try await perform(.stream) { try $0.clearLocation() }
    }

    func openHeartbeat() async throws {
        if remoteMode {
            // The tunnel replaces the heartbeat connection; build it on the control thread.
            try await perform(.heartbeat) { try $0.openRemoteTunnel() }
            return
        }
        try await perform(.heartbeat, on: heartbeatExecutor) { try $0.openHeartbeat() }
    }

    func enableRemotePairing(_ data: Data) async -> Bool {
        guard let session, !data.isEmpty else { return false }
        session.remotePairing = data
        remoteMode = true
        return true
    }

    func runHeartbeat() async throws {
        if remoteMode {
            // No separate heartbeat connection on this route; just stay alive until cancelled.
            while !Task.isCancelled { try await Task.sleep(for: .seconds(60)) }
            return
        }
        // `start()` opens the heartbeat before anything else, so this only answers it.
        while !Task.isCancelled {
            try await perform(.heartbeat, on: heartbeatExecutor) { try $0.beat() }
        }
    }

    func close() async {
        channelOpen = false
        guard let session else { return }
        // Queued behind any in-flight call on each executor, so a handle is never freed while
        // a blocking call is still using it.
        _ = try? await control.run { session.closeChannel() }
        _ = try? await heartbeatExecutor.run { session.closeHeartbeat() }
    }
}
#endif
