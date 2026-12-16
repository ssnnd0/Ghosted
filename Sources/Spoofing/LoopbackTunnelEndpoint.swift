// The UDP end of the loopback tunnel. iOS only (Network framework + CryptoKit).
//
// The WireGuard app on this phone is told, by the config Ghosted shares, to send its tunnel to
// 127.0.0.1:51820. This class listens there and feeds every datagram to `WireGuardResponder`,
// which answers the handshake and reflects tunnelled packets back. See that type for the why.
//
// NOT yet run against the real WireGuard app. If the status line never leaves "Waiting for the
// WireGuard tunnel", either the tunnel is off or its handshake is not reaching this port.

#if canImport(Network) && canImport(CryptoKit)
import Foundation
@preconcurrency import Network
import GhostedCore

final class LoopbackTunnelEndpoint: @unchecked Sendable {

    private let queue = DispatchQueue(label: "ghosted.loopback.tunnel")
    private var responder: WireGuardResponder?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var reflectedPackets = 0
    /// What went through the tunnel, for the failure message: counts by kind and the last few packets.
    private var seenCounts: [String: Int] = [:]
    private var recentPackets: [String] = []
    private var triedFallback = false

    private let statusLock = NSLock()
    private var status = "Tunnel responder not started"
    private var handshakeSeen = false

    /// True once the WireGuard app has completed a handshake with us.
    var isUp: Bool {
        statusLock.lock(); defer { statusLock.unlock() }
        return handshakeSeen
    }

    /// Latest human-readable state, safe to read from any thread.
    var statusText: String {
        statusLock.lock(); defer { statusLock.unlock() }
        return status
    }

    /// A short account of the tunnel's traffic, safe to read from any thread. Shown in the error when
    /// Ghosted cannot reach the phone's own services, so a screenshot says which step broke.
    var diagnostics: String {
        statusLock.lock(); defer { statusLock.unlock() }
        guard handshakeSeen else { return "WireGuard has not connected to Ghosted yet" }
        let kinds = seenCounts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
        let last = recentPackets.suffix(6).joined(separator: " | ")
        return "tunnel carried: \(kinds.isEmpty ? "nothing" : kinds); last: \(last.isEmpty ? "none" : last)"
    }

    private func note(packet: [UInt8]) {
        let summary = PacketSummary.describe(packet)
        // Group by protocol and flags, e.g. "TCP SYN" or "UDP".
        let parts = summary.split(separator: " ")
        let kind = parts.count >= 2 ? parts.dropFirst().prefix(2).joined(separator: " ") : summary
        statusLock.lock()
        seenCounts[kind, default: 0] += 1
        recentPackets.append(summary)
        if recentPackets.count > 8 { recentPackets.removeFirst(recentPackets.count - 8) }
        statusLock.unlock()
    }

    /// Called on the endpoint's own queue whenever `statusText` changes.
    var onStatusChange: (@Sendable (String) -> Void)?

    private func setStatus(_ text: String) {
        statusLock.lock()
        let changed = status != text
        status = text
        statusLock.unlock()
        if changed { onStatusChange?(text) }
    }

    func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            do {
                responder = try WireGuardResponder(staticPrivateKey: WireGuardIdentity.loadOrCreate())
            } catch {
                setStatus("Tunnel responder failed to start: \(error)")
                return
            }
            listen(loopbackOnly: true)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
            setStatus("Tunnel responder stopped")
        }
    }

    // MARK: Listening

    /// Binds 127.0.0.1 first, so nothing off the phone can reach it and no Local Network prompt is
    /// needed. If that bind fails, falls back once to every interface.
    private func listen(loopbackOnly: Bool) {
        let port = NWEndpoint.Port(rawValue: WireGuardLoopbackConfig.listenPort)!
        do {
            let listener: NWListener
            if loopbackOnly {
                let parameters = NWParameters.udp
                parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: .udp, on: port)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.setStatus("Waiting for the WireGuard tunnel on port \(port.rawValue)")
                case .failed(let error):
                    self.listener?.cancel()
                    self.listener = nil
                    if loopbackOnly, !self.triedFallback {
                        self.triedFallback = true
                        self.listen(loopbackOnly: false)
                    } else {
                        self.setStatus("Could not listen on port \(port.rawValue): \(error)")
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            if loopbackOnly, !triedFallback {
                triedFallback = true
                listen(loopbackOnly: false)
            } else {
                setStatus("Could not listen on port \(port.rawValue): \(error)")
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections.removeValue(forKey: id)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection else { return }
            if let data, !data.isEmpty { self.process([UInt8](data), from: connection) }
            if error == nil { self.receive(on: connection) } else { connection.cancel() }
        }
    }

    // MARK: Packets

    private func process(_ datagram: [UInt8], from connection: NWConnection) {
        guard var current = responder else { return }
        let outcome = current.handle(datagram)
        responder = current

        for reply in outcome.replies {
            connection.send(content: Data(reply), completion: .contentProcessed({ _ in }))
        }

        switch outcome.event {
        case .handshakeCompleted:
            statusLock.lock(); handshakeSeen = true; statusLock.unlock()
            reflectedPackets = 0
            statusLock.lock(); seenCounts.removeAll(); recentPackets.removeAll(); statusLock.unlock()
            setStatus("WireGuard tunnel connected")
        case .reflected:
            if let packet = outcome.plainPacket { note(packet: packet) }
            reflectedPackets += 1
            // Status changes cost a main-thread hop for the UI, so report the first and then every 25th.
            if reflectedPackets == 1 || reflectedPackets % 25 == 0 {
                setStatus("WireGuard tunnel live: \(reflectedPackets) packets looped back")
            }
        case .keepAlive:
            break
        case .dropped(let why):
            setStatus("WireGuard tunnel: ignored a packet (\(why))")
        @unknown default:
            break   // GhostedCore is built for distribution, so the compiler requires this.
        }
    }
}
#else
import Foundation

/// Placeholder for hosts without CryptoKit (the Linux type-check). The real endpoint above is
/// what ships in the app; this keeps the rest of the app layer type-checking there.
final class LoopbackTunnelEndpoint: @unchecked Sendable {
    var isUp: Bool { false }
    var statusText: String { "Tunnel responder unavailable on this platform" }
    var diagnostics: String { "tunnel responder unavailable on this platform" }
    var onStatusChange: (@Sendable (String) -> Void)?
    func start() {}
    func stop() {}
}
#endif
