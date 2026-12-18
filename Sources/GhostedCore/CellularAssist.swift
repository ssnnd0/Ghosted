// Connecting with Wi-Fi off.
//
// iOS lets a device's own developer services (lockdownd) answer only when it does not think the
// request came in over the cellular interface. With Wi-Fi not joined and mobile data on, it decides
// the loopback tunnel's traffic is cellular and resets the connection. With Wi-Fi joined (to any
// network, internet or not), or with mobile data off, it answers. An app cannot add a Wi-Fi
// interface, and a VPN shows up as a tunnel, so the only lever is switching mobile data off for
// the moment of connecting. iOS has no API for that; the Shortcuts app has the action. This file
// holds the decision and the Shortcuts links so they can be tested off-device.
//
// Sources: atelierstore/Atelier#37 (quotes the idevice author, StikDebug#259) and SideStore's
// "Cellular Refresh", which uses the same two shortcuts.

import Foundation

public enum CellularAssist {
    /// Shortcut that turns mobile data off and then opens Ghosted.
    public static let dataOffShortcut = "Ghosted Data Off"
    /// Shortcut that turns mobile data on and then opens Ghosted.
    public static let dataOnShortcut = "Ghosted Data On"

    /// The network picture at the moment of connecting.
    public struct Network: Equatable, Sendable {
        public var wifi: Bool
        public var cellular: Bool
        public init(wifi: Bool, cellular: Bool) { self.wifi = wifi; self.cellular = cellular }
    }

    /// True when iOS will refuse the loopback connection: no Wi-Fi, and cellular is what is up.
    public static func blocksLoopback(_ network: Network) -> Bool {
        !network.wifi && network.cellular
    }

    /// `shortcuts://run-shortcut?name=…`, with the name percent-encoded.
    public static func runURL(_ name: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: name)]
        return parts.url
    }

    public static let setupSteps: [String] = [
        "Open the Shortcuts app and make a shortcut named exactly \"\(dataOffShortcut)\" with two actions: Set Mobile Data to Off, then Open App → Ghosted.",
        "Make a second shortcut named \"\(dataOnShortcut)\": Set Mobile Data to On, then Open App → Ghosted.",
        "Turn Wi-Fi off and tap Connect. Ghosted runs the first shortcut, connects while mobile data is off, then runs the second to bring data back.",
    ]

    public static let explanation =
        "With Wi-Fi off, iOS refuses the connection to its own developer services because it takes it for cellular traffic. "
        + "Ghosted can't change that, so it switches mobile data off for a few seconds while it connects."
}
