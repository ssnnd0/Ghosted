import Testing
import Foundation
@testable import GhostedCore

@Suite("Loopback VPN")
struct LoopbackVPNTests {

    @Test("Config routes only the host address and looks like SideStore's")
    func shape() throws {
        let c = try WireGuardLoopbackConfig.make(hostAddress: "10.7.0.1", privateKey: "PRIV", peerPublicKey: "PUB")
        #expect(c.contains("[Interface]"))
        #expect(c.contains("Address = 10.7.0.10/24"))
        #expect(c.contains("AllowedIPs = 10.7.0.1/32"))
        #expect(c.contains("Endpoint = 127.0.0.1:51820"))
        #expect(c.contains("PrivateKey = PRIV"))
        #expect(c.contains("PublicKey = PUB"))
    }

    @Test("A different host address moves the whole tunnel with it")
    func customHost() throws {
        let c = try WireGuardLoopbackConfig.make(hostAddress: "10.9.4.1", privateKey: "A", peerPublicKey: "B")
        #expect(c.contains("Address = 10.9.4.10/24"))
        #expect(c.contains("AllowedIPs = 10.9.4.1/32"))
    }

    @Test("Generated keys are 32 bytes of base64, the private one clamped")
    func keys() throws {
        var rng = SystemRandomNumberGenerator()
        let priv = try #require(Data(base64Encoded: WireGuardLoopbackConfig.randomKey(clamp: true, using: &rng)))
        let pub = try #require(Data(base64Encoded: WireGuardLoopbackConfig.randomKey(clamp: false, using: &rng)))
        #expect(priv.count == 32 && pub.count == 32)
        #expect(priv[0] & 7 == 0)
        #expect(priv[31] & 128 == 0 && priv[31] & 64 == 64)
    }

    @Test("generate() gives a config with real-looking keys")
    func generate() throws {
        let c = try WireGuardLoopbackConfig.generate()
        let keys = c.split(separator: "\n").filter { $0.contains("Key = ") }
        #expect(keys.count == 2)
        // Split on the first " = " only: base64 keys end in "=" padding.
        #expect(keys.allSatisfy { line in
            guard let range = line.range(of: " = ") else { return false }
            let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            return Data(base64Encoded: value)?.count == 32
        })
    }

    @Test("Both apps have setup steps")
    func steps() {
        for app in LoopbackVPNApp.allCases { #expect(!app.setupSteps.isEmpty) }
    }

    @Test("A host ending in .10 gets a different device address")
    func collision() throws {
        let c = try WireGuardLoopbackConfig.make(hostAddress: "10.7.0.10", privateKey: "A", peerPublicKey: "B")
        #expect(c.contains("Address = 10.7.0.11/24"))
        #expect(c.contains("AllowedIPs = 10.7.0.10/32"))
    }

    @Test("Malformed host addresses are rejected")
    func invalidHosts() {
        for bad in ["", "10.7.0", "10.7.0.256", "10.7.0.x", "a.b.c.d", "10.7.0.1/32", "10.7.0.1\nX = 1", "1.2.3.4.5"] {
            #expect(throws: WireGuardLoopbackConfig.ConfigError.invalidHostAddress(bad)) {
                try WireGuardLoopbackConfig.make(hostAddress: bad, privateKey: "A", peerPublicKey: "B")
            }
        }
    }
}
