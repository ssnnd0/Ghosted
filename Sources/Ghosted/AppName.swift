// The name Ghosted shows for itself inside the app. iOS-only.
//
// This is not the Home Screen label. iOS fixes that when the app is installed
// (CFBundleDisplayName in Info.plist) and gives an app no API to change it afterwards, so the
// setting below only renames the app in its own screens, messages and spoken text. To change
// the label under the icon, set the name when the IPA is signed (see docs/APP-NAME.md).

#if os(iOS)
import UIKit

@MainActor
enum AppName {
    private static let key = "GhostedAppName"
    static let maxLength = 24

    /// The label iOS shows under the icon for this install.
    static var homeScreenName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? "Ghosted"
    }

    /// What the app calls itself on screen: the saved name, or the Home Screen name.
    static var current: String {
        let saved = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (saved?.isEmpty == false) ? saved! : homeScreenName
    }

    /// Saves a name; an empty one restores the default.
    static func set(_ name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
        if trimmed.isEmpty || trimmed == homeScreenName {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }
}
#endif
