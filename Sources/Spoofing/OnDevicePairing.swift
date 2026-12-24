#if os(iOS)
// Pairs this iPhone with itself so Ghosted can make its own remote-pairing file (iOS 27, no
// computer). Advertises a pairable host over Bonjour, waits for Settings to connect, shows the
// six-digit code, and stores the resulting file in the Keychain like Ghosted Setup's file.
//
// What the user does: tap the button, open Settings > Privacy & Security > Developer Mode, choose
// "Pair with Ghosted Setup on this iPhone", then type the code Ghosted shows (it arrives as a
// notification too, because Ghosted is behind Settings). Needs Wi-Fi joined, as PhonePair reports.
//
// EXPERIMENTAL: never run on a phone. The pairing exchange is in `RemotePairingHost`.
import Foundation
import GhostedCore
#if canImport(Darwin)
import Darwin
#endif

enum OnDevicePairingError: Error, LocalizedError {
    case unsupported
    case failed(String)
    case cancelled
    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "This build cannot pair on the phone. Install the native build, or use a pairing file from a computer."
        case .failed(let why): return why
        case .cancelled: return "Pairing was cancelled."
        }
    }
}

#if canImport(Darwin) && canImport(IDevice)

final class OnDevicePairing: NSObject, NetServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var service: NetService?
    private var cancelled = false
    private var publishError: String?

    /// Waits for Settings to connect and pairs. Returns when the file is saved in the Keychain.
    /// - Parameters:
    ///   - onStatus: short progress text for the screen.
    ///   - onPIN: the six-digit code to type into Settings.
    func run(onStatus: @escaping @Sendable (String) -> Void,
             onPIN: @escaping @Sendable (String) -> Void) async throws {
        let host = try RemotePairingHost()
        let (fd, port) = try Self.listen()
        begin(listener: fd)
        defer { stop() }

        await MainActor.run {
            let published = NetService(domain: "", type: RemotePairingHost.serviceType,
                                       name: host.serviceName, port: Int32(port))
            published.delegate = self
            published.setTXTRecord(NetService.data(fromTXTRecord: host.txtRecords))
            published.publish()
            self.remember(published)
        }
        onStatus("Open Settings, Privacy & Security, Developer Mode, and choose “\(RemotePairingHost.hostName)”.")

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { [self] in
                let connection = accept(fd, nil, nil)
                if connection < 0 {
                    lock.lock(); let was = cancelled; let why = publishError; lock.unlock()
                    continuation.resume(throwing: was ? OnDevicePairingError.cancelled
                                                      : OnDevicePairingError.failed(why ?? "Nothing connected to the pairing host."))
                    return
                }
                defer { close(connection) }
                onStatus("Settings connected. Type the code it asks for.")
                do { continuation.resume(returning: try host.pair(connection: connection, onPIN: onPIN)) }
                catch { continuation.resume(throwing: error) }
            }
        }
        guard PairingStore.saveRemoteChecked(data) else {
            throw OnDevicePairingError.failed("Pairing finished but the file could not be saved.")
        }
        onStatus("Paired. The pairing file is saved on this iPhone.")
    }

    // Plain synchronous helpers: NSLock cannot be taken directly from async code under Swift 6.
    private func begin(listener fd: Int32) {
        lock.lock(); listener = fd; cancelled = false; publishError = nil; lock.unlock()
    }

    private func remember(_ published: NetService) {
        lock.lock(); service = published; lock.unlock()
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        stop()
    }

    private func stop() {
        lock.lock()
        let fd = listener; listener = -1
        let published = service; service = nil
        lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
        if let published { DispatchQueue.main.async { published.stop() } }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        lock.lock(); publishError = "Could not advertise on the network (\(errorDict)). Allow Local Network for Ghosted in Settings."
        lock.unlock()
        stop()
    }

    /// Dual-stack listener on any free port.
    private static func listen() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OnDevicePairingError.failed("socket: \(String(cString: strerror(errno)))") }
        var off: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else {
            let why = String(cString: strerror(errno)); close(fd)
            throw OnDevicePairingError.failed("listen: \(why)")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(fd, $0, &length) } }
        return (fd, UInt16(bigEndian: address.sin6_port))
    }
}

#else

/// Builds without the device library (plain IPA, host type-check) cannot pair.
final class OnDevicePairing: @unchecked Sendable {
    func run(onStatus: @escaping @Sendable (String) -> Void,
             onPIN: @escaping @Sendable (String) -> Void) async throws {
        throw OnDevicePairingError.unsupported
    }
    func cancel() {}
}

#endif
#endif
