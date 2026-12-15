import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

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

/// Where Ghosted gets the developer disk image by itself, so nobody has to find and copy it.
///
/// The files are the personalized DDI published by the doronz88/DeveloperDiskImage repository
/// (the same source StikDebug-style tools use). On iOS 17 and newer the image is the same for
/// every device; the device-specific signing happens when it is mounted. Each file is pinned by
/// SHA-256 so a changed or tampered download is rejected rather than mounted.
public enum DiskImageSource {
    public struct File: Sendable, Equatable {
        public let name: String
        public let url: URL
        public let sha256: String
        public let bytes: Int
    }

    private static let base = "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/"
        + "PersonalizedImages/Xcode_iOS_DDI_Personalized/"

    public static let files: [File] = [
        File(name: "BuildManifest.plist", url: URL(string: base + "BuildManifest.plist")!,
             sha256: "3c4eee2be4a0a853044dc32dbbd62699302b1dfd317aaf4f1cf36368b7639bb0", bytes: 800_656),
        File(name: "Image.dmg.trustcache", url: URL(string: base + "Image.dmg.trustcache")!,
             sha256: "f0fb56da2829f69b8aae113584349635738e68d77c82a726ed72040890f16bf4", bytes: 1_851),
        File(name: "Image.dmg", url: URL(string: base + "Image.dmg")!,
             sha256: "0de55b0ccde9d5790c9c9f4e1a413225443fce7ea75acb503aca11e7d8156646", bytes: 17_084_416),
    ]

    public static var totalBytes: Int { files.reduce(0) { $0 + $1.bytes } }

    public static let mismatchMessage = "The downloaded disk image does not match the version Ghosted expects, "
        + "so it was not used. The upstream image may have been updated: install the newest Ghosted, "
        + "or import the files by hand."
}

/// SHA-256 of a file, streamed so the 17 MB image never has to sit in memory twice.
public enum FileDigest {
    public static func sha256Hex(of url: URL) throws -> String? {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }
}
