import Foundation

/// The loopback-VPN apps Ghosted can work alongside. Ghosted cannot run its own tunnel: that needs
/// the Network Extension entitlement, which free Apple IDs (Sideloadly) don't get. Both options
/// below are separate apps that already hold it.
public enum LoopbackVPNApp: String, CaseIterable, Sendable {
    case localDevVPN
    case wireGuard

    public var displayName: String {
        switch self {
        case .localDevVPN: return "LocalDevVPN"
        case .wireGuard:   return "WireGuard"
        }
    }

    /// Short setup instructions shown in the connect guide.
    public var setupSteps: [String] {
        switch self {
        case .localDevVPN:
            return ["Install LocalDevVPN, open it and tap Connect.",
                    "Stay on Wi‑Fi while you use Ghosted."]
        case .wireGuard:
            return ["Install WireGuard from the App Store.",
                    "Tap Share WireGuard config below and open it in WireGuard to import the tunnel.",
                    "Turn the tunnel on and stay on Wi‑Fi while you use Ghosted."]
        }
    }
}

/// Builds a WireGuard config that routes only the loopback host address through the tunnel
/// (the same shape SideStore's `SideStore.conf` uses). The peer endpoint is local, so no real
/// handshake partner exists; the keys only need to be well-formed.
public enum WireGuardLoopbackConfig {
    public static let listenPort: UInt16 = 51820

    /// 32 random bytes, base64, as WireGuard expects. `clamp` applies the Curve25519 private-key bit pattern.
    public static func randomKey<G: RandomNumberGenerator>(clamp: Bool, using rng: inout G) -> String {
        var bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }
        if clamp {
            bytes[0] &= 248
            bytes[31] = (bytes[31] & 127) | 64
        }
        return Data(bytes).base64EncodedString()
    }

    /// `hostAddress` is the address Ghosted connects to (default 10.7.0.1). The device side of the
    /// tunnel takes `.10` in the same /24.
    public static func make(hostAddress: String, privateKey: String, peerPublicKey: String) -> String {
        let parts = hostAddress.split(separator: ".")
        let prefix = parts.count == 4 ? parts.prefix(3).joined(separator: ".") : "10.7.0"
        return """
        [Interface]
        PrivateKey = \(privateKey)
        Address = \(prefix).10/24

        [Peer]
        PublicKey = \(peerPublicKey)
        AllowedIPs = \(hostAddress)/32
        Endpoint = 127.0.0.1:\(listenPort)
        PersistentKeepalive = 25

        """
    }

    public static func generate(hostAddress: String = "10.7.0.1") -> String {
        var rng = SystemRandomNumberGenerator()
        return make(hostAddress: hostAddress,
                    privateKey: randomKey(clamp: true, using: &rng),
                    peerPublicKey: randomKey(clamp: false, using: &rng))
    }
}
