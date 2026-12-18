import Foundation
import Security
import UIKit
import GhostedUpdaterFFI

/// Everything the Updater screen shows, and the steps behind its one button:
/// look up the newest Ghosted build on GitHub, download it, sign it with the user's Apple ID and
/// install it through the loopback tunnel.
@MainActor
final class UpdaterModel: ObservableObject {

    struct Release: Equatable {
        let name: String        // e.g. "Ghosted native build (rolling, v0.1.42)"
        let published: Date?
        let assetURL: URL
        let size: Int64
        var version: String {
            // The rolling release title ends in ", v0.1.N)".
            if let range = name.range(of: #"v\d+\.\d+\.\d+"#, options: .regularExpression) { return String(name[range]) }
            return name
        }
    }

    enum Phase: Equatable { case idle, checking, downloading, installing, done, failed }

    // MARK: Published state
    @Published var release: Release?
    @Published var phase: Phase = .idle
    @Published var message = "Check GitHub for the newest Ghosted build."
    @Published var progress: Double?
    @Published var log: [String] = []
    @Published var tunnelText = "Tunnel responder not started"
    @Published var tunnelUp = false
    @Published var hasPairing = PairingKeeper.load() != nil
    @Published var appleID = UserDefaults.standard.string(forKey: "appleID") ?? ""
    @Published var password = ""
    @Published var codePrompt: CodePrompt?
    @Published var installedVersion = UserDefaults.standard.string(forKey: "installedVersion")

    struct CodePrompt: Identifiable, Equatable { let id = UUID(); let lastError: String? }

    private let endpoint = LoopbackTunnelEndpoint()
    private let keepAlive = KeepAlive()
    private var codeContinuation: ((String?) -> Void)?

    static let repo = "ssnnd0/Ghosted"
    static let tag = "native-latest"
    static let assetName = "Ghosted-native-unsigned.ipa"

    var busy: Bool { [.checking, .downloading, .installing].contains(phase) }
    var upToDate: Bool { release != nil && release?.version == installedVersion }

    init() {
        endpoint.onStatusChange = { [weak self] text in
            Task { @MainActor in self?.refreshTunnel(text) }
        }
        endpoint.start()
        keepAlive.start()
    }

    private func refreshTunnel(_ text: String? = nil) {
        tunnelText = text ?? endpoint.statusText
        tunnelUp = endpoint.isUp
    }

    // MARK: Pairing and tunnel

    func importPairing(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
            message = "That file isn't a pairing file (pairing.plist)."
            return
        }
        hasPairing = PairingKeeper.save(data)
        message = hasPairing ? "Pairing file saved." : "Couldn't save the pairing file to the Keychain."
    }

    /// The WireGuard config for *this* app's tunnel responder, written to a temp file.
    func wireGuardConfigURL() throws -> URL {
        let config = try WireGuardIdentity.loopbackConfig()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Ghosted-Updater-loopback.conf")
        try config.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: GitHub

    func check() async {
        phase = .checking
        message = "Asking GitHub…"
        defer { if phase == .checking { phase = .idle } }
        do {
            release = try await Self.fetchRelease()
            message = upToDate ? "You already have \(release!.version)." : "Newest build: \(release!.version)."
        } catch {
            phase = .failed
            message = "Couldn't reach GitHub: \(error.localizedDescription)"
        }
    }

    nonisolated static func fetchRelease() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/tags/\(tag)")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ghosted-updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw UpdaterError("The native Ghosted build isn't published on GitHub yet. Try again in a few minutes.")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]],
              let asset = assets.first(where: { $0["name"] as? String == assetName }),
              let urlString = asset["browser_download_url"] as? String, let url = URL(string: urlString) else {
            throw UpdaterError("GitHub's answer had no \(assetName).")
        }
        let formatter = ISO8601DateFormatter()
        return Release(name: json["name"] as? String ?? tag,
                       published: (json["published_at"] as? String).flatMap(formatter.date(from:)),
                       assetURL: url,
                       size: (asset["size"] as? NSNumber)?.int64Value ?? 0)
    }

    // MARK: Install

    func install() async {
        guard !busy else { return }
        log.removeAll()
        guard let pairing = PairingKeeper.load() else { return fail("Add the pairing file first (step 1).") }
        guard tunnelUp else { return fail("The WireGuard tunnel isn't connected yet (step 2).") }
        let id = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !password.isEmpty else { return fail("Enter your Apple ID and password.") }

        do {
            if release == nil { release = try await Self.fetchRelease() }
            guard let release else { return }

            phase = .downloading
            message = "Downloading \(release.version)…"
            progress = 0
            let ipa = try await download(release)

            phase = .installing
            progress = nil
            message = "Signing and installing. Keep this app open."
            let result = await Self.runInstall(ipa: ipa, appleID: id, password: password, pairing: pairing, model: self)
            switch result {
            case .success:
                installedVersion = release.version
                UserDefaults.standard.set(release.version, forKey: "installedVersion")
                UserDefaults.standard.set(id, forKey: "appleID")
                phase = .done
                progress = nil
                message = "Installed \(release.version). Open Ghosted."
            case .failure(let error):
                fail(error.message)
            }
            try? FileManager.default.removeItem(at: ipa)
        } catch {
            fail((error as? UpdaterError)?.message ?? error.localizedDescription)
        }
    }

    private func fail(_ text: String) {
        phase = .failed
        progress = nil
        message = text
    }

    private func download(_ release: Release) async throws -> URL {
        var request = URLRequest(url: release.assetURL)
        request.setValue("ghosted-updater", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let total = max(response.expectedContentLength, release.size)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Ghosted.ipa")
        try? FileManager.default.removeItem(at: destination)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var buffer = Data()
        var received: Int64 = 0
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 18 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0 { progress = Double(received) / Double(total) }
            }
        }
        try handle.write(contentsOf: buffer)
        received += Int64(buffer.count)
        if total > 0, received != total { throw UpdaterError("The download was cut short (\(received) of \(total) bytes).") }
        return destination
    }

    // MARK: Apple verification code

    /// Called from the install thread; blocks it until the user answers.
    nonisolated func requestCode(lastError: String?) -> String? {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer: String?
        Task { @MainActor in
            self.codeContinuation = { code in answer = code; semaphore.signal() }
            self.codePrompt = CodePrompt(lastError: lastError)
        }
        semaphore.wait()
        return answer
    }

    func submitCode(_ code: String?) {
        codePrompt = nil
        codeContinuation?(code?.trimmingCharacters(in: .whitespaces))
        codeContinuation = nil
    }

    // MARK: FFI

    fileprivate func note(_ line: String) { log.append(line); if log.count > 40 { log.removeFirst() } }

    struct UpdaterError: Error { let message: String; init(_ m: String) { message = m } }

    nonisolated static func runInstall(ipa: URL, appleID: String, password: String, pairing: Data,
                                       model: UpdaterModel) async -> Result<String, UpdaterError> {
        await Task.detached(priority: .userInitiated) { () -> Result<String, UpdaterError> in
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("updater").path
            let bridge = Bridge(model: model)
            var callbacks = GuCallbacks()
            callbacks.ctx = Unmanaged.passUnretained(bridge).toOpaque()
            callbacks.log = { ctx, message in
                guard let ctx, let message else { return }
                let text = String(cString: message)
                let model = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue().model
                Task { @MainActor in model.note(text) }
            }
            callbacks.progress = { ctx, fraction in
                guard let ctx else { return }
                let model = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue().model
                Task { @MainActor in model.progress = Double(fraction) }
            }
            callbacks.ask_code = { ctx, lastError, out, cap in
                guard let ctx, let out, cap > 1 else { return 0 }
                let model = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue().model
                guard let code = model.requestCode(lastError: lastError.map { String(cString: $0) }) else { return 0 }
                let bytes = Array(code.utf8.prefix(cap - 1))
                for (i, b) in bytes.enumerated() { out[i] = CChar(bitPattern: b) }
                out[bytes.count] = 0
                return bytes.count
            }

            let errorCapacity = 2048
            var error = [CChar](repeating: 0, count: errorCapacity)
            let status: Int32 = pairing.withUnsafeBytes { raw in
                ipa.path.withCString { ipaC in appleID.withCString { idC in password.withCString { pwC in
                    "10.7.0.1".withCString { hostC in support.withCString { supportC in
                        gu_install(ipaC, idC, pwC, raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                   hostC, supportC, callbacks, &error, errorCapacity)
                    } }
                } } }
            }
            withExtendedLifetime(bridge) {}
            let text = String(cString: error)
            return status == 0 ? .success(text) : .failure(UpdaterError(text))
        }.value
    }
}

private final class Bridge: @unchecked Sendable {
    let model: UpdaterModel
    init(model: UpdaterModel) { self.model = model }
}

/// The pairing file, kept in this app's own Keychain item.
enum PairingKeeper {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "GhostedUpdater",
         kSecAttrAccount as String: "pairing"]
    }

    static func save(_ data: Data) -> Bool {
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
}
