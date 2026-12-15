import Foundation

#if canImport(CryptoKit)
import CryptoKit

/// The responder half of a WireGuard tunnel, with no sockets: bytes in, bytes out.
///
/// WHY THIS EXISTS. A free Apple ID cannot sign the Network Extension entitlement, so Ghosted
/// cannot run its own tunnel. Instead the WireGuard app (App Store) runs the tunnel and sends it to
/// `127.0.0.1:51820`. Something on the phone has to answer. This type is that peer: it completes the
/// Noise IKpsk2 handshake from the WireGuard paper (section 5.4), decrypts every packet the tunnel
/// carries, swaps the IP source and destination, and encrypts it back. Traffic the phone sends to
/// `10.7.0.1` therefore returns as traffic *from* `10.7.0.1` to the phone itself, and reaches
/// lockdownd on the phone's own address. Swapping the two addresses leaves the IP header checksum
/// and the TCP/UDP pseudo-header checksum valid (both are sums, so order is irrelevant).
///
/// Nothing here has been run against the real WireGuard app yet. It IS checked against
/// independently produced known-answer vectors (`WireGuardResponderTests`).
public struct WireGuardResponder: Sendable {

    public enum Event: Equatable, Sendable {
        case handshakeCompleted
        /// A tunnelled IP packet was returned with its addresses swapped.
        case reflected(packetBytes: Int)
        case keepAlive
        case dropped(String)
    }

    public struct Outcome: Sendable {
        public var replies: [[UInt8]]
        public var event: Event
        /// For `.reflected`: the tunnelled IP packet as the phone sent it (before the addresses were
        /// swapped), without WireGuard's padding. Lets the app show what went through the tunnel.
        public var plainPacket: [UInt8]? = nil
    }

    private struct Session: Sendable {
        var remoteIndex: UInt32
        var sendKey: [UInt8]
        var receiveKey: [UInt8]
        var sendCounter: UInt64 = 0
        var highestReceived: UInt64?
        var replayWindow: UInt64 = 0
    }

    private static let construction = Array("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    private static let identifier = Array("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8)
    private static let labelMAC1 = Array("mac1----".utf8)

    private let staticPrivate: [UInt8]
    public let staticPublic: [UInt8]
    private let mac1Key: [UInt8]
    private let ephemeralSource: @Sendable () -> [UInt8]
    private let indexSource: @Sendable () -> UInt32

    private var sessions: [UInt32: Session] = [:]
    private var lastTimestamp: [UInt8]?

    /// - Parameters:
    ///   - staticPrivateKey: our 32-byte Curve25519 key. Its public half goes into the shared config.
    ///   - ephemeralSource / indexSource: random sources, injectable so tests are deterministic.
    public init(staticPrivateKey: [UInt8],
                ephemeralSource: @escaping @Sendable () -> [UInt8] = { (0..<32).map { _ in UInt8.random(in: 0...255) } },
                indexSource: @escaping @Sendable () -> UInt32 = { UInt32.random(in: 1...UInt32.max) }) throws {
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(staticPrivateKey))
        staticPrivate = staticPrivateKey
        staticPublic = [UInt8](key.publicKey.rawRepresentation)
        mac1Key = BLAKE2s.hash(Self.labelMAC1 + staticPublic)
        self.ephemeralSource = ephemeralSource
        self.indexSource = indexSource
    }

    public static func publicKey(forPrivate privateKey: [UInt8]) throws -> [UInt8] {
        [UInt8](try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(privateKey)).publicKey.rawRepresentation)
    }

    // MARK: Entry point

    /// Handles one UDP datagram from the WireGuard app.
    public mutating func handle(_ datagram: [UInt8]) -> Outcome {
        guard datagram.count >= 4, datagram[1] == 0, datagram[2] == 0, datagram[3] == 0 else {
            return Outcome(replies: [], event: .dropped("malformed header"))
        }
        switch datagram[0] {
        case 1: return handleInitiation(datagram)
        case 4: return handleTransport(datagram)
        default: return Outcome(replies: [], event: .dropped("unsupported message type \(datagram[0])"))
        }
    }

    // MARK: Handshake

    private static func hash(_ parts: [UInt8]...) -> [UInt8] { BLAKE2s.hash(parts.flatMap { $0 }) }

    private static func dh(_ privateKey: [UInt8], _ publicKey: [UInt8]) throws -> [UInt8] {
        let priv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(privateKey))
        let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(publicKey))
        return try priv.sharedSecretFromKeyAgreement(with: pub).withUnsafeBytes { [UInt8]($0) }
    }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 4)
        for i in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: counter >> (8 * UInt64(i)))) }
        return try ChaChaPoly.Nonce(data: Data(bytes))
    }

    /// Returns ciphertext followed by the 16-byte tag.
    static func seal(key: [UInt8], counter: UInt64, plaintext: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        let box = try ChaChaPoly.seal(Data(plaintext), using: SymmetricKey(data: key),
                                      nonce: nonce(counter), authenticating: Data(aad))
        return [UInt8](box.ciphertext) + [UInt8](box.tag)
    }

    static func open(key: [UInt8], counter: UInt64, sealed: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        guard sealed.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(counter),
                                           ciphertext: Data(sealed[0..<sealed.count - 16]),
                                           tag: Data(sealed[(sealed.count - 16)...]))
        return [UInt8](try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: Data(aad)))
    }

    private mutating func handleInitiation(_ msg: [UInt8]) -> Outcome {
        func drop(_ why: String) -> Outcome { Outcome(replies: [], event: .dropped(why)) }
        guard msg.count == 148 else { return drop("initiation has \(msg.count) bytes, expected 148") }

        let expectedMAC1 = BLAKE2s.hash(Array(msg[0..<116]), key: mac1Key, outputLength: 16)
        guard Array(msg[116..<132]) == expectedMAC1 else { return drop("initiation mac1 does not match our public key") }

        let senderIndex = Self.readLittleEndian32(msg, at: 4)
        let ephemeralPublic = Array(msg[8..<40])
        let encryptedStatic = Array(msg[40..<88])
        let encryptedTimestamp = Array(msg[88..<116])

        do {
            var chain = Self.hash(Self.construction)
            var h = Self.hash(chain, Self.identifier)
            h = Self.hash(h, staticPublic)

            chain = BLAKE2s.kdf(key: chain, input: ephemeralPublic, count: 1)[0]
            h = Self.hash(h, ephemeralPublic)

            var step = BLAKE2s.kdf(key: chain, input: try Self.dh(staticPrivate, ephemeralPublic), count: 2)
            chain = step[0]
            let initiatorPublic = try Self.open(key: step[1], counter: 0, sealed: encryptedStatic, aad: h)
            h = Self.hash(h, encryptedStatic)

            step = BLAKE2s.kdf(key: chain, input: try Self.dh(staticPrivate, initiatorPublic), count: 2)
            chain = step[0]
            let timestamp = try Self.open(key: step[1], counter: 0, sealed: encryptedTimestamp, aad: h)
            h = Self.hash(h, encryptedTimestamp)

            // TAI64N timestamps are big-endian, so byte-wise comparison orders them. Rejecting a
            // non-increasing one stops a captured initiation from being replayed.
            if let last = lastTimestamp, !last.lexicographicallyPrecedes(timestamp) {
                return drop("stale or replayed handshake timestamp")
            }
            lastTimestamp = timestamp

            // Response.
            let ephemeralPrivate = ephemeralSource()
            let responsePublic = try Self.publicKey(forPrivate: ephemeralPrivate)
            let localIndex = indexSource()

            chain = BLAKE2s.kdf(key: chain, input: responsePublic, count: 1)[0]
            h = Self.hash(h, responsePublic)
            chain = BLAKE2s.kdf(key: chain, input: try Self.dh(ephemeralPrivate, ephemeralPublic), count: 1)[0]
            chain = BLAKE2s.kdf(key: chain, input: try Self.dh(ephemeralPrivate, initiatorPublic), count: 1)[0]
            let psk = [UInt8](repeating: 0, count: 32)
            let triple = BLAKE2s.kdf(key: chain, input: psk, count: 3)
            chain = triple[0]
            h = Self.hash(h, triple[1])
            let empty = try Self.seal(key: triple[2], counter: 0, plaintext: [], aad: h)

            var body: [UInt8] = [2, 0, 0, 0]
            body += Self.littleEndian(localIndex, bytes: 4)
            body += Self.littleEndian(senderIndex, bytes: 4)
            body += responsePublic
            body += empty
            let mac1 = BLAKE2s.hash(body, key: BLAKE2s.hash(Self.labelMAC1 + initiatorPublic), outputLength: 16)
            let response = body + mac1 + [UInt8](repeating: 0, count: 16)

            // Transport keys: the first is the initiator's sending key, so it is our receiving key.
            let transport = BLAKE2s.kdf(key: chain, input: [], count: 2)
            sessions[localIndex] = Session(remoteIndex: senderIndex, sendKey: transport[1], receiveKey: transport[0])
            // Keep only a couple of sessions: the current one and the one it replaced.
            if sessions.count > 2, let oldest = sessions.keys.first(where: { $0 != localIndex }) {
                sessions.removeValue(forKey: oldest)
            }
            return Outcome(replies: [response], event: .handshakeCompleted)
        } catch {
            return drop("handshake failed: \(error)")
        }
    }

    // MARK: Transport

    private mutating func handleTransport(_ msg: [UInt8]) -> Outcome {
        func drop(_ why: String) -> Outcome { Outcome(replies: [], event: .dropped(why)) }
        guard msg.count >= 32 else { return drop("transport message too short") }

        let receiver = Self.readLittleEndian32(msg, at: 4)
        let counter = Self.readLittleEndian64(msg, at: 8)
        guard var session = sessions[receiver] else { return drop("no session for index \(receiver)") }

        let plain: [UInt8]
        do {
            plain = try Self.open(key: session.receiveKey, counter: counter, sealed: Array(msg[16...]), aad: [])
        } catch {
            return drop("transport authentication failed")
        }

        // Replay window of 64, as in the WireGuard paper's section 5.4.6.
        if let highest = session.highestReceived {
            if counter > highest {
                let shift = counter - highest
                session.replayWindow = shift >= 64 ? 0 : session.replayWindow << shift
                session.replayWindow |= 1
                session.highestReceived = counter
            } else {
                let behind = highest - counter
                guard behind < 64, session.replayWindow & (1 << behind) == 0 else {
                    return drop("replayed or too-old counter \(counter)")
                }
                session.replayWindow |= 1 << behind
            }
        } else {
            session.highestReceived = counter
            session.replayWindow = 1
        }

        if plain.isEmpty {
            sessions[receiver] = session
            return Outcome(replies: [], event: .keepAlive)
        }

        guard let swapped = Self.swappingAddresses(plain) else {
            sessions[receiver] = session
            return drop("not an IPv4/IPv6 packet")
        }

        do {
            let sealed = try Self.seal(key: session.sendKey, counter: session.sendCounter, plaintext: swapped, aad: [])
            var out: [UInt8] = [4, 0, 0, 0]
            out += Self.littleEndian(session.remoteIndex, bytes: 4)
            out += Self.littleEndian(session.sendCounter, bytes: 8)
            out += sealed
            session.sendCounter += 1
            sessions[receiver] = session
            let length = Self.packetLength(plain)
            return Outcome(replies: [out], event: .reflected(packetBytes: length),
                           plainPacket: Array(plain.prefix(length)))
        } catch {
            return drop("could not encrypt reply: \(error)")
        }
    }

    /// Exchanges the source and destination address of an IPv4 or IPv6 packet in place, keeping
    /// the trailing zero padding WireGuard adds. Returns nil for anything else.
    static func swappingAddresses(_ packet: [UInt8]) -> [UInt8]? {
        guard let first = packet.first else { return nil }
        var out = packet
        switch first >> 4 {
        case 4:
            guard packet.count >= 20 else { return nil }
            out.replaceSubrange(12..<16, with: packet[16..<20])
            out.replaceSubrange(16..<20, with: packet[12..<16])
        case 6:
            guard packet.count >= 40 else { return nil }
            out.replaceSubrange(8..<24, with: packet[24..<40])
            out.replaceSubrange(24..<40, with: packet[8..<24])
        default:
            return nil
        }
        return out
    }

    /// The IP packet's own length, ignoring WireGuard's padding to a multiple of 16.
    static func packetLength(_ packet: [UInt8]) -> Int {
        guard let first = packet.first else { return 0 }
        if first >> 4 == 4, packet.count >= 4 { return min(packet.count, Int(packet[2]) << 8 | Int(packet[3])) }
        if first >> 4 == 6, packet.count >= 6 { return min(packet.count, 40 + (Int(packet[4]) << 8 | Int(packet[5]))) }
        return packet.count
    }

    // MARK: Little-endian helpers

    private static func littleEndian<T: FixedWidthInteger>(_ value: T, bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> T(8 * $0)) }
    }

    private static func readLittleEndian32(_ b: [UInt8], at o: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << UInt32(8 * $1) }
    }

    private static func readLittleEndian64(_ b: [UInt8], at o: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << UInt64(8 * $1) }
    }
}

/// Our WireGuard identity: one Curve25519 key, created once and kept, so the config shared into
/// the WireGuard app keeps matching what the responder answers with.
public enum WireGuardIdentity {
    public static let defaultsKey = "wireGuardResponderPrivateKey"

    public static func loadOrCreate(defaults: UserDefaults = .standard) -> [UInt8] {
        if let stored = defaults.string(forKey: defaultsKey), let data = Data(base64Encoded: stored), data.count == 32 {
            return [UInt8](data)
        }
        let fresh = [UInt8](Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
        defaults.set(Data(fresh).base64EncodedString(), forKey: defaultsKey)
        return fresh
    }

    public static let interfaceKeyDefaultsKey = "wireGuardInterfaceKey"

    /// The config to import into the WireGuard app. Its peer public key is ours, so the tunnel
    /// handshakes with `WireGuardResponder`. The interface key is random but kept, so sharing the
    /// config twice gives the same tunnel.
    public static func loopbackConfig(hostAddress: String = "10.7.0.1",
                                      defaults: UserDefaults = .standard) throws -> String {
        let responderKey = loadOrCreate(defaults: defaults)
        let interfaceKey: String
        if let stored = defaults.string(forKey: interfaceKeyDefaultsKey), Data(base64Encoded: stored)?.count == 32 {
            interfaceKey = stored
        } else {
            var rng = SystemRandomNumberGenerator()
            interfaceKey = WireGuardLoopbackConfig.randomKey(clamp: true, using: &rng)
            defaults.set(interfaceKey, forKey: interfaceKeyDefaultsKey)
        }
        return try WireGuardLoopbackConfig.make(hostAddress: hostAddress, privateKey: interfaceKey,
                                                peerPublicKey: publicKeyBase64(forPrivate: responderKey))
    }

    public static func publicKeyBase64(forPrivate privateKey: [UInt8]) throws -> String {
        Data(try WireGuardResponder.publicKey(forPrivate: privateKey)).base64EncodedString()
    }
}
#endif
