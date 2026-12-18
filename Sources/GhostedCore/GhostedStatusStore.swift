import Foundation
#if canImport(Security)
import Security
#endif

/// Hands `GhostedStatus` from the app to the widget extension, which is a separate process.
///
/// Two routes, tried in order, because Ghosted is sideloaded with a free Apple ID:
///
/// 1. **App Group container.** The proper route. It works only when the signed app really has the
///    `com.apple.security.application-groups` entitlement, which free accounts cannot get, so the
///    check is whether the container exists, not whether the call returns.
/// 2. **Keychain, shared by team.** A free profile carries a `TEAMID.*` keychain group, so the app and
///    its extension (same team) can both use the group `TEAMID.ghosted.shared`. The team id is read
///    from the keychain itself. Not verified on a phone; if iOS refuses, `load()` returns nil and
///    the widget says to open Ghosted.
///
/// The Live Activity does not use the store: ActivityKit carries its own state.
public enum GhostedStatusStore {
    static let fileName = "ghosted-status.json"
    static let keychainService = "ghosted.status"
    static let keychainAccount = "current"

    public static func encode(_ status: GhostedStatus) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(status)
    }

    public static func decode(_ data: Data) -> GhostedStatus? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(GhostedStatus.self, from: data)
    }

    @discardableResult
    public static func save(_ status: GhostedStatus) -> Bool {
        guard let data = encode(status) else { return false }
        var saved = false
        if let url = groupFileURL { saved = (try? data.write(to: url, options: .atomic)) != nil }
        #if canImport(Security)
        if keychainWrite(data) { saved = true }
        #endif
        return saved
    }

    public static func load() -> GhostedStatus? {
        var found: [GhostedStatus] = []
        if let url = groupFileURL, let data = try? Data(contentsOf: url), let status = decode(data) {
            found.append(status)
        }
        #if canImport(Security)
        if let data = keychainRead(), let status = decode(data) { found.append(status) }
        #endif
        return found.max { $0.updatedAt < $1.updatedAt }
    }

    // MARK: App Group

    /// The host app's bundle id, whichever of the two processes is asking.
    static var hostBundleID: String? {
        guard var id = Bundle.main.bundleIdentifier else { return nil }
        if id.hasSuffix(".GhostedWidgets") { id.removeLast(".GhostedWidgets".count) }
        return id
    }

    private static var groupFileURL: URL? {
        // Apple platforms only; swift-corelibs-foundation has no app groups.
        #if canImport(Security)
        guard let host = hostBundleID else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.\(host)")?
            .appendingPathComponent(fileName)
        #else
        return nil
        #endif
    }

    // MARK: Keychain

    #if canImport(Security)
    private static func teamID() -> String? {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ghosted.teamprobe",
            kSecAttrAccount as String: "probe",
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &result)
        if status == errSecItemNotFound {
            var add = probe
            add.removeValue(forKey: kSecReturnAttributes as String)
            add[kSecValueData as String] = Data([0])
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecSuccess || status == errSecDuplicateItem {
                status = SecItemCopyMatching(probe as CFDictionary, &result)
            }
        }
        guard status == errSecSuccess,
              let attrs = result as? [String: Any],
              let group = attrs[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first, !team.isEmpty
        else { return nil }
        return String(team)
    }

    private static func keychainQuery() -> [String: Any]? {
        guard let team = teamID() else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessGroup as String: "\(team).ghosted.shared",
        ]
    }

    private static func keychainWrite(_ data: Data) -> Bool {
        guard let query = keychainQuery() else { return false }
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        // The widget can be asked to draw while the phone is locked.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func keychainRead() -> Data? {
        guard var query = keychainQuery() else { return nil }
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    #endif
}
