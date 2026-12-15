import Foundation

/// Checks for the two files the user brings from a trusted computer. Pure logic, so the app can
/// say "that is not a pairing file" at import time instead of failing later inside the device
/// library with a code number.
public enum PairingFileCheck {

    public enum Problem: Error, Equatable, LocalizedError, Sendable {
        case notAPropertyList
        case missingKeys([String])

        public var errorDescription: String? {
            switch self {
            case .notAPropertyList:
                return "That file is not a pairing file. Pick the .plist or .mobiledevicepairing file made for this iPhone."
            case .missingKeys(let keys):
                return "That looks like a property list but not a pairing file (missing \(keys.joined(separator: ", ")))."
            }
        }
    }

    /// Keys every lockdown pairing record carries.
    public static let requiredKeys = ["HostID", "SystemBUID", "HostCertificate", "HostPrivateKey",
                                      "DeviceCertificate", "RootCertificate"]

    /// Shape check only. The device library still has the last word when a session starts.
    public static func validate(_ data: Data) throws {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else { throw Problem.notAPropertyList }
        let missing = requiredKeys.filter { dictionary[$0] == nil }
        if !missing.isEmpty { throw Problem.missingKeys(missing) }
    }
}

public enum DiskImageFolderCheck {
    /// What the mount step reads from `Documents/DDI`.
    public static let requiredFiles = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]

    public static func missing(from fileNames: [String]) -> [String] {
        requiredFiles.filter { !fileNames.contains($0) }
    }

    public static func message(forMissing missing: [String]) -> String? {
        missing.isEmpty ? nil : "That folder is missing \(missing.joined(separator: ", ")). "
            + "Pick the folder that holds BuildManifest.plist, Image.dmg and Image.dmg.trustcache."
    }
}
