import Foundation

/// The loopback-VPN apps Ghosted can work alongside. Ghosted cannot run its own tunnel: that needs
/// the Network Extension entitlement, which free Apple IDs (Sideloadly) don't get. Both options
/// below are separate apps that already hold it. LocalDevVPN was pulled from the App Store, so
/// WireGuard (answered by Ghosted's own `WireGuardResponder`) is the route to use.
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
            return ["Only if you already have it installed: open it and tap Connect.",
                    "It is no longer on the App Store, so new installs are not possible."]
        case .wireGuard:
            return ["Install WireGuard from the App Store.",
                    "Tap Share WireGuard config below and open it in WireGuard to import the tunnel.",
                    "Keep Ghosted open, turn the tunnel on, and stay on Wi‑Fi while you use Ghosted."]
        }
    }
}

/// Builds a WireGuard config that routes only the loopback host address through the tunnel
/// (the same shape SideStore's `SideStore.conf` uses). The peer endpoint is local, so no real
/// handshake partner exists; the keys only need to be well-formed. This mirrors SideStore's
/// config and has NOT been verified on a device. It only works with `WireGuardResponder` running
/// in Ghosted, and the peer key must be that responder's public key (`WireGuardIdentity.loopbackConfig`).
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

    public enum ConfigError: Error, Equatable, Sendable {
        case invalidHostAddress(String)
    }

    /// Four dot-separated 0-255 numbers, nothing else.
    static func ipv4Octets(_ address: String) -> [Int]? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let nums = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber) else { return nil }
            return Int(part)
        }
        return nums.count == 4 && nums.allSatisfy { (0...255).contains($0) } ? nums : nil
    }

    /// `hostAddress` is the address Ghosted connects to (default 10.7.0.1). The device side of the
    /// tunnel takes `.10` in the same /24, or `.11` if the host itself is `.10`.
    public static func make(hostAddress: String, privateKey: String, peerPublicKey: String) throws -> String {
        guard let o = ipv4Octets(hostAddress) else { throw ConfigError.invalidHostAddress(hostAddress) }
        let host = o.map(String.init).joined(separator: ".")
        let deviceOctet = o[3] == 10 ? 11 : 10
        return """
        [Interface]
        PrivateKey = \(privateKey)
        Address = \(o[0]).\(o[1]).\(o[2]).\(deviceOctet)/24

        [Peer]
        PublicKey = \(peerPublicKey)
        AllowedIPs = \(host)/32
        Endpoint = 127.0.0.1:\(listenPort)
        PersistentKeepalive = 25

        """
    }

    public static func generate(hostAddress: String = "10.7.0.1") throws -> String {
        var rng = SystemRandomNumberGenerator()
        return try make(hostAddress: hostAddress,
                    privateKey: randomKey(clamp: true, using: &rng),
                    peerPublicKey: randomKey(clamp: false, using: &rng))
    }
}
