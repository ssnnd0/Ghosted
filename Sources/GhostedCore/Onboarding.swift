import Foundation

/// The first-launch setup walkthrough, as data. The screen that shows it lives in the app layer;
/// keeping the wording and order here means they are tested and cannot drift from the checklist.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome, pairingFile, wireGuard, background, connect

    public var title: String {
        switch self {
        case .welcome:       return "Set up Ghosted"
        case .pairingFile:   return "Add your pairing file"
        case .wireGuard:     return "Set up WireGuard"
        case .background:    return "Keep running in the background"
        case .connect:       return "Connect"
        }
    }

    public var symbol: String {
        switch self {
        case .welcome:       return "hand.wave.fill"
        case .pairingFile:   return "key.fill"
        case .wireGuard:     return "network"
        case .background:    return "moon.zzz.fill"
        case .connect:       return "bolt.horizontal.circle.fill"
        }
    }

    public var summary: String {
        switch self {
        case .welcome:
            return "Ghosted moves this iPhone's location by itself, with no computer attached. That needs a few "
                + "things from you once. This takes about ten minutes, and you can leave and come back."
        case .pairingFile:
            return "A pairing file is what lets Ghosted prove to this iPhone that it is trusted. It is made on a "
                + "computer you have already trusted."
        case .wireGuard:
            return "Ghosted cannot create a VPN itself, so it borrows the WireGuard app to reach this iPhone's own "
                + "developer services."
        case .background:
            return "You can leave Ghosted and use other apps while the location keeps being shared. Here is what "
                + "that depends on."
        case .connect:
            return "Ghosted checks each piece and opens the location channel."
        }
    }

    public var instructions: [String] {
        switch self {
        case .welcome:
            return ["You will need: this iPhone on iOS 17.4 or newer, a computer once (for the pairing file), "
                    + "and the WireGuard app from the App Store.",
                    "Ghosted sets up the rest itself: it checks your iOS version and downloads Apple's developer disk "
                    + "image (about 17 MB) in the background, so stay online for the first minute. Developer Mode is a "
                    + "system setting that a sideloaded app already needs, so it should already be on.",
                    "Ghosted has no account and no analytics. Your pairing file, disk image and settings stay on this iPhone. "
                    + "Looking up places and planning routes sends those searches and coordinates to the map and routing "
                    + "services Ghosted uses."]
        case .pairingFile:
            return ["On a computer that you have connected to this iPhone and trusted, make a pairing file "
                    + "(for example with the idevice_pair tool).",
                    "Put it in a folder this iPhone can open (Files, iCloud Drive or the Ghosted folder in Files).",
                    "Tap the button below and choose that folder once. Ghosted imports the pairing file from it by itself, now and whenever it changes."]
        case .wireGuard:
            return ["Install WireGuard from the App Store.",
                    "Tap Share config below and open it in WireGuard to add the Ghosted tunnel.",
                    "Stay connected to Wi-Fi (any network, internet or not), or set up the two Shortcuts in the README to connect on mobile data only. Switch to WireGuard and turn the tunnel on, then come back here. Ghosted stays alive while you "
                    + "switch."]
        case .background:
            return BackgroundLimits.lines
        case .connect:
            return ["Tap Connect. If a step fails, the message says which one and what to do."]
        }
    }

    public var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    public var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    public var position: Int { rawValue + 1 }
    public static var count: Int { allCases.count }
}

/// What iOS lets a sideloaded app do while it is not on screen, said plainly. Shown in the
/// walkthrough and the README, so users are not promised more than the system allows.
public enum BackgroundLimits {
    public static let lines: [String] = [
        "Ghosted keeps itself alive with silent audio and a background location privilege. You will see a "
            + "location indicator while it runs. You can go to the Home Screen, lock the phone or use other apps.",
        "Do not swipe Ghosted away in the app switcher. That ends it, including the part WireGuard talks to, "
            + "and the location returns to normal.",
        "WireGuard is a separate app and stays on by itself. Keep its tunnel switched on.",
        "A phone call, Siri, other audio apps, Low Power Mode or a hot phone can still make iOS suspend Ghosted. "
            + "It tries to resume, but this cannot be guaranteed.",
        "After a restart, open Ghosted and turn the WireGuard tunnel on again.",
        "With a free Apple ID the app expires after 7 days and must be installed again.",
        "Keeping audio and location running uses noticeably more battery.",
    ]
}

/// Remembers whether the walkthrough has been finished, so it only appears on first launch.
public enum OnboardingProgress {
    public static let completedKey = "ghosted.onboardingCompleted"

    public static func isCompleted(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: completedKey)
    }

    public static func markCompleted(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey)
    }

    /// For "Run setup again" in Settings.
    public static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: completedKey)
    }
}
