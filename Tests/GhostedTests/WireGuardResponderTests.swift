import Testing
import Foundation
@testable import GhostedCore

#if canImport(CryptoKit)
private func bytes(_ hex: String) -> [UInt8] {
    var out = [UInt8](); var i = hex.startIndex
    while i < hex.endIndex {
        let j = hex.index(i, offsetBy: 2)
        out.append(UInt8(hex[i..<j], radix: 16)!); i = j
    }
    return out
}

/// Every value below was produced by a separate Python implementation of the WireGuard paper's
/// handshake (cryptography + hashlib), with fixed keys, so the Swift responder is compared with
/// bytes it did not generate. This does NOT prove interoperability with the real WireGuard app.
@Suite("WireGuard responder")
struct WireGuardResponderTests {
    static let staticPrivate = bytes("0708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20212223242526")
    static let ephemeral = bytes("1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b")
    static let initiation = bytes("0100000044332211ad65f789413560b97cc68d0b9cb23e96bb43fd2f71a6c9952d7573064b76742398f02f757c37623b1229b15f265f10b5da7f85db5f9d25817c517f4bceea04dad79619d865646ddada72f642a44c6e4cfd3828662be39164d133f2bb91318206321720bf881ba965a8daf677df8174ad9d64db443ee14b12155a4e9a00000000000000000000000000000000")
    static let response = bytes("02000000ddccbbaa4433221190dbd262611b71c7df5250325d03806dfe088fd74f276ab097d6060c1db8b52660a8d520927be57b4020a6e70ccda4dbc4b147365bd9a5ac0b62eb30f806159500000000000000000000000000000000")
    static let data = bytes("04000000ddccbbaa000000000000000077eda84977640322ff72dda1f96262ef14589456add5ada29e296b0657fb56b7e8ccf76aa05318006459356980b7eec18756bf3c855305f7d95204fda787fe43")
    static let reflected = bytes("040000004433221100000000000000002f8b3e5e02aff9e8665becc776c8a4403d95cc360298da4f6b7cbd3e95920c9bdb8d8497ece90d9b0f6223b6e474446997f304cf912edb1140b9b5d1958a3e77")
    static let keepAlive = bytes("04000000ddccbbaa0100000000000000b1599cc08cf2b1c7818df31dcb601e3a")
    static let responderIndex: UInt32 = 2864434397

    func make() throws -> WireGuardResponder {
        let e = Self.ephemeral
        return try WireGuardResponder(staticPrivateKey: Self.staticPrivate,
                                      ephemeralSource: { e }, indexSource: { Self.responderIndex })
    }

    @Test("Public key derives from the private key")
    func publicKey() throws {
        #expect(try make().staticPublic == bytes("07b8c542487686a78301855fcb6d3f6a8a911cd7f1983a9b44dc9dcd22839d23"))
    }

    @Test("An initiation produces exactly the expected 92-byte response")
    func handshake() throws {
        var r = try make()
        let out = r.handle(Self.initiation)
        #expect(out.event == .handshakeCompleted)
        #expect(out.replies == [Self.response])
    }

    @Test("A tunnelled packet comes back with source and destination swapped")
    func reflect() throws {
        var r = try make()
        _ = r.handle(Self.initiation)
        let out = r.handle(Self.data)
        #expect(out.event == .reflected(packetBytes: 40))
        #expect(out.replies == [Self.reflected])
    }

    @Test("A keepalive is accepted and not answered")
    func keepalive() throws {
        var r = try make()
        _ = r.handle(Self.initiation)
        let out = r.handle(Self.keepAlive)
        #expect(out.event == .keepAlive)
        #expect(out.replies.isEmpty)
    }

    @Test("A replayed transport packet is dropped")
    func replay() throws {
        var r = try make()
        _ = r.handle(Self.initiation)
        _ = r.handle(Self.data)
        if case .dropped = r.handle(Self.data).event { return }
        Issue.record("replayed packet was accepted")
    }

    @Test("A replayed initiation is refused")
    func replayedInitiation() throws {
        var r = try make()
        _ = r.handle(Self.initiation)
        if case .dropped = r.handle(Self.initiation).event { return }
        Issue.record("replayed initiation was accepted")
    }

    @Test("Tampered messages and unknown sessions are dropped")
    func tampering() throws {
        var r = try make()
        var bad = Self.initiation; bad[20] ^= 1
        if case .dropped = r.handle(bad).event {} else { Issue.record("bad mac1 accepted") }
        if case .dropped = r.handle(Self.data).event {} else { Issue.record("data without session accepted") }
        _ = r.handle(Self.initiation)
        var flipped = Self.data; flipped[flipped.count - 1] ^= 1
        if case .dropped = r.handle(flipped).event {} else { Issue.record("tampered packet accepted") }
    }

    @Test("IPv4 and IPv6 swaps exchange exactly the address fields")
    func swapping() throws {
        var v4 = [UInt8](repeating: 0, count: 32); v4[0] = 0x45
        for i in 0..<4 { v4[12 + i] = UInt8(10 + i); v4[16 + i] = UInt8(50 + i) }
        let s4 = try #require(WireGuardResponder.swappingAddresses(v4))
        #expect(Array(s4[12..<16]) == Array(v4[16..<20]) && Array(s4[16..<20]) == Array(v4[12..<16]))
        #expect(Array(s4[0..<12]) == Array(v4[0..<12]) && Array(s4[20...]) == Array(v4[20...]))

        var v6 = [UInt8](repeating: 0, count: 48); v6[0] = 0x60
        for i in 0..<16 { v6[8 + i] = UInt8(i); v6[24 + i] = UInt8(100 + i) }
        let s6 = try #require(WireGuardResponder.swappingAddresses(v6))
        #expect(Array(s6[8..<24]) == Array(v6[24..<40]) && Array(s6[24..<40]) == Array(v6[8..<24]))

        #expect(WireGuardResponder.swappingAddresses([0x20, 1, 2]) == nil)
        #expect(WireGuardResponder.swappingAddresses([]) == nil)
    }

    @Test("The shared config names our public key as the peer and stays the same on re-share")
    func sharedConfig() throws {
        let suite = "ghosted.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try WireGuardIdentity.loopbackConfig(defaults: defaults)
        let second = try WireGuardIdentity.loopbackConfig(defaults: defaults)
        #expect(first == second)
        let priv = WireGuardIdentity.loadOrCreate(defaults: defaults)
        #expect(first.contains("PublicKey = \(try WireGuardIdentity.publicKeyBase64(forPrivate: priv))"))
        #expect(first.contains("AllowedIPs = 10.7.0.1/32"))
    }
}
#endif
