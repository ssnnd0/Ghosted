// Reaching the phone's own developer services without a VPN app.
//
// From iOS 26.4 the phone checks where a connection to its own services came from. A connection
// that is sourced from one of the phone's own local IPv4 addresses and looped back inside the
// phone is accepted, so the loopback VPN (WireGuard, LocalDevVPN) is not needed on that route.
// That needs a local, non-point-to-point IPv4 interface to exist: Wi-Fi (en0), or the Personal
// Hotspot bridge (bridge100) while on cellular. Pure cellular (pdp_ip0) is point to point and does
// not loop back, and neither does Airplane Mode.
//
// Source: the ldprobe research note (github.com/zhosix/ldprobe), tested on iOS 26.4.2 and 27.0.x,
// not on 27.3. This file only decides which interface to use and what to tell the user.

import Foundation

public struct LocalInterface: Equatable, Sendable {
    public var name: String
    public var address: String   // dotted IPv4
    public init(name: String, address: String) { self.name = name; self.address = address }
}

public enum DirectLink {
    /// The port the iOS 27 pairing tunnel listens on.
    public static let tunnelPort: UInt16 = 49152

    /// Picks the interface to source the connection from: Wi-Fi first, then the Personal Hotspot
    /// bridge. Anything else (cellular, VPN tunnels, loopback, AirDrop) cannot loop back locally.
    public static func pick(from interfaces: [LocalInterface]) -> LocalInterface? {
        func usable(_ i: LocalInterface) -> Bool {
            !i.address.hasPrefix("169.254.") && !i.address.hasPrefix("127.") && i.address != "0.0.0.0"
        }
        for prefix in ["en0", "bridge"] {
            if let found = interfaces.first(where: { $0.name.hasPrefix(prefix) && usable($0) }) { return found }
        }
        return nil
    }

    /// What to tell the user when `pick` found nothing.
    public static let noInterfaceAdvice =
        "No local network interface to connect through. Join any Wi-Fi network (it needs no internet), "
        + "or turn on Personal Hotspot in Settings to use mobile data only. Airplane Mode and bare "
        + "mobile data do not work for the direct route."
}
