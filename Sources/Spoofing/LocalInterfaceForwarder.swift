#if os(iOS)
// Forwards 127.0.0.1:<port> to the phone's own service on `<port>`, sourcing the upstream
// connection from a local interface address and looping it back inside the phone. This is what
// replaces the loopback VPN app on iOS 26.4+: see `DirectLink` in GhostedCore for the why and
// the sources. The device library keeps connecting to 127.0.0.1, so it needs no change.
//
// EXPERIMENTAL. Written from the ldprobe note's description (dual-stack socket, IPv4-mapped
// addresses, IPV6_BOUND_IF = lo0, bound to the interface address). Never run on a phone.

import Foundation
import GhostedCore
#if canImport(Darwin)
import Darwin
#endif

final class LocalInterfaceForwarder: @unchecked Sendable {
    enum ForwarderError: Error, LocalizedError {
        case unsupported
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .unsupported: return "The direct route needs iOS."
            case .failed(let why): return why
            }
        }
    }

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var running = false
    private var lastUpstreamError = ""

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    /// Last upstream failure, for the Connect screen's error text.
    var diagnostics: String { lock.lock(); defer { lock.unlock() }; return lastUpstreamError }

    #if canImport(Darwin)

    /// IPv4 addresses of every interface that is up.
    static func interfaces() -> [LocalInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [LocalInterface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let sa = entry.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inPointer in
                var address = inPointer.pointee.sin_addr
                inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN))
            }
            found.append(LocalInterface(name: String(cString: entry.ifa_name), address: String(cString: buffer)))
        }
        return found
    }

    /// Starts listening on 127.0.0.1:`port`. Each accepted connection is forwarded to
    /// `via.address`:`port` through the loopback path.
    func start(via: LocalInterface, port: UInt16) throws {
        stop()
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ForwarderError.failed("socket: \(String(cString: strerror(errno)))") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            let why = String(cString: strerror(errno)); close(fd)
            throw ForwarderError.failed("listen on 127.0.0.1:\(port): \(why)")
        }
        lock.lock(); listener = fd; running = true; lastUpstreamError = ""; lock.unlock()

        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }   // closed by stop()
                Thread.detachNewThread { [self] in
                    do {
                        let upstream = try Self.connectUpstream(address: via.address, port: port)
                        Self.pump(client, upstream)
                    } catch {
                        lock.lock(); lastUpstreamError = "\(via.name) \(via.address):\(port): \(error.localizedDescription)"; lock.unlock()
                        close(client)
                    }
                }
            }
        }
    }

    func stop() {
        lock.lock(); let fd = listener; listener = -1; running = false; lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    /// Dual-stack socket, IPv4-mapped addresses, pinned to lo0, sourced from the interface address.
    private static func connectUpstream(address: String, port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ForwarderError.failed("socket: \(String(cString: strerror(errno)))") }
        func fail(_ step: String) -> ForwarderError {
            let why = String(cString: strerror(errno)); close(fd)
            return .failed("\(step): \(why)")
        }
        var off: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        var index = if_nametoindex("lo0")
        guard index != 0,
              setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0
        else { throw fail("pin to lo0") }

        func mapped(_ port: UInt16) throws -> sockaddr_in6 {
            var sa = sockaddr_in6()
            sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sa.sin6_family = sa_family_t(AF_INET6)
            sa.sin6_port = port.bigEndian
            guard inet_pton(AF_INET6, "::ffff:\(address)", &sa.sin6_addr) == 1 else {
                close(fd); throw ForwarderError.failed("\(address) is not an IPv4 address")
            }
            return sa
        }
        var source = try mapped(0)
        var destination = try mapped(port)
        let bound = withUnsafePointer(to: &source) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        guard bound == 0 else { throw fail("bind source") }
        let connected = withUnsafePointer(to: &destination) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        guard connected == 0 else { throw fail("connect") }
        return fd
    }

    /// Copies bytes both ways until either side closes, then closes both.
    private static func pump(_ a: Int32, _ b: Int32) {
        func copy(from: Int32, to: Int32) {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = read(from, &buffer, buffer.count)
                if n <= 0 { break }
                var sent = 0
                while sent < n {
                    let w = buffer.withUnsafeBytes { write(to, $0.baseAddress! + sent, n - sent) }
                    if w <= 0 { shutdown(from, SHUT_RDWR); shutdown(to, SHUT_RDWR); return }
                    sent += w
                }
            }
            shutdown(from, SHUT_RDWR); shutdown(to, SHUT_RDWR)
        }
        let group = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            group.enter()
            Thread.detachNewThread { copy(from: from, to: to); group.leave() }
        }
        group.notify(queue: .global()) { close(a); close(b) }
    }

    #else
    // Host type-check builds (Linux) have no Darwin socket options; the real file is built by Xcode.
    static func interfaces() -> [LocalInterface] { [] }
    func start(via: LocalInterface, port: UInt16) throws { throw ForwarderError.unsupported }
    func stop() {}
    #endif
}
#endif
