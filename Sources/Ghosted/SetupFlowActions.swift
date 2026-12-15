// The three things the user does by hand during setup: import the pairing file, import the disk
// image folder, and hand the WireGuard config to the WireGuard app. Shared by the first-launch
// walkthrough and the Connect screen in Settings, so both behave the same. iOS-only.

#if os(iOS)
import UIKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import UniformTypeIdentifiers
import GhostedCore

@MainActor
final class SetupFlowActions: NSObject, UIDocumentPickerDelegate {
    private weak var presenter: UIViewController?
    private let model: AppModel
    /// Called after anything changes, so the screen can redraw its status.
    var onChange: (@MainActor () -> Void)?

    private enum Kind { case pairing, diskImage }
    private var pending: Kind?

    init(presenter: UIViewController, model: AppModel) {
        self.presenter = presenter
        self.model = model
    }

    // MARK: Status

    private var importingDiskImage = false
    /// 0...1 while the disk image downloads, nil otherwise.
    private(set) var diskImageProgress: Double?
    private(set) var diskImageStatus: String?
    var isDownloadingDiskImage: Bool { diskImageProgress != nil }

    var pairingSaved: Bool { (try? PairingStore.load()) != nil }

    var diskImageMissing: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: SpoofingSession.ddiDirectory.path)) ?? []
        return DiskImageFolderCheck.missing(from: names)
    }

    // MARK: Pickers

    func pickPairingFile() { pick(.pairing) }
    func pickDiskImage() { pick(.diskImage) }

    private func pick(_ kind: Kind) {
        pending = kind
        let types: [UTType] = kind == .pairing ? [.data] : [.folder]
        // A copy for the pairing file (one small file); in place for the folder, so its files can be copied.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: kind == .pairing)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let kind = pending else { return }
        pending = nil
        switch kind {
        case .pairing: importPairingFile(from: url)
        case .diskImage: importDiskImage(from: url)
        }
    }

    private func importPairingFile(from url: URL) {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            if size > 1_000_000 {
                throw ImportFailure(errorDescription: "That file is too large to be a pairing file. Choose the .plist (or .mobiledevicepairing) file made by idevice_pair.")
            }
            let data = try Data(contentsOf: url)
            try PairingFileCheck.validate(data)
            try PairingStore.save(data)
            if let view = presenter?.view { Toast.show("Pairing file saved", in: view) }
        } catch {
            showError("Couldn't import the pairing file", error)
        }
        onChange?()
    }

    private struct ImportFailure: LocalizedError {
        let errorDescription: String?
    }

    private func importDiskImage(from folder: URL) {
        guard !importingDiskImage else { return }
        importingDiskImage = true
        let destination = SpoofingSession.ddiDirectory
        // Image.dmg is large, so copy off the main thread.
        Task { [weak self] in
            let outcome: Result<Void, Error> = await Task.detached {
                Result {
                    let scoped = folder.startAccessingSecurityScopedResource()
                    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                    let fm = FileManager.default
                    let names = try fm.contentsOfDirectory(atPath: folder.path)
                    if let message = DiskImageFolderCheck.message(forMissing: DiskImageFolderCheck.missing(from: names)) {
                        throw ImportFailure(errorDescription: message)
                    }
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    // Copy everything to a staging folder first, so a failed copy never leaves a mix of
                    // old and new files in the real folder.
                    let staging = destination.deletingLastPathComponent().appendingPathComponent("ddi-staging")
                    if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
                    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                    defer { try? fm.removeItem(at: staging) }
                    for name in DiskImageFolderCheck.requiredFiles {
                        try fm.copyItem(at: folder.appendingPathComponent(name),
                                        to: staging.appendingPathComponent(name))
                    }
                    for name in DiskImageFolderCheck.requiredFiles {
                        let target = destination.appendingPathComponent(name)
                        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                        try fm.moveItem(at: staging.appendingPathComponent(name), to: target)
                    }
                }
            }.value
            guard let self else { return }
            self.importingDiskImage = false
            switch outcome {
            case .success:
                if let view = self.presenter?.view { Toast.show("Disk image files imported", in: view) }
            case .failure(let error):
                self.showError("Couldn't import the disk image folder", error)
            }
            self.onChange?()
        }
    }

    // MARK: Disk image download

    /// Downloads the personalized disk image, checks each file against its pinned SHA-256, and only
    /// then replaces the files in `Documents/DDI`.
    func downloadDiskImage() {
        guard !importingDiskImage, !isDownloadingDiskImage else { return }
        importingDiskImage = true
        diskImageProgress = 0
        diskImageStatus = "Starting download…"
        onChange?()
        let destination = SpoofingSession.ddiDirectory
        Task { [weak self] in
            let files = DiskImageSource.files
            let total = Double(DiskImageSource.totalBytes)
            var done = 0.0
            var failure: Error?
            let fm = FileManager.default
            let staging = destination.deletingLastPathComponent().appendingPathComponent("ddi-staging")
            do {
                try? fm.removeItem(at: staging)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                for file in files {
                    await MainActor.run {
                        self?.diskImageStatus = "Downloading \(file.name)…"
                        self?.onChange?()
                    }
                    let (data, response) = try await URLSession.shared.data(for: URLRequest(url: file.url))
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        throw ImportFailure(errorDescription: "The download server answered \(http.statusCode) for \(file.name).")
                    }
                    let staged = staging.appendingPathComponent(file.name)
                    try data.write(to: staged)
                    if let digest = try FileDigest.sha256Hex(of: staged), digest != file.sha256 {
                        throw ImportFailure(errorDescription: DiskImageSource.mismatchMessage)
                    }
                    done += Double(file.bytes)
                    await MainActor.run {
                        self?.diskImageProgress = done / total
                        self?.onChange?()
                    }
                }
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                for name in DiskImageFolderCheck.requiredFiles {
                    let target = destination.appendingPathComponent(name)
                    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                    try fm.moveItem(at: staging.appendingPathComponent(name), to: target)
                }
            } catch {
                failure = error
            }
            try? fm.removeItem(at: staging)
            guard let self else { return }
            self.importingDiskImage = false
            self.diskImageProgress = nil
            self.diskImageStatus = nil
            if let failure {
                self.showError("Couldn't download the disk image", failure)
            } else if let view = self.presenter?.view {
                Toast.show("Disk image ready", in: view)
            }
            self.onChange?()
        }
    }

    // MARK: WireGuard

    /// Writes a loopback WireGuard config to a temp file and opens the share sheet so it can be
    /// imported into the WireGuard app. The keys are generated once and kept, so re-sharing gives the
    /// same tunnel. The peer key is the one Ghosted's own responder answers with, so the tunnel can
    /// only complete its handshake while Ghosted is running.
    func shareWireGuardConfig() {
        let config: String
        #if canImport(CryptoKit)
        do {
            config = try WireGuardIdentity.loopbackConfig()
        } catch {
            showError("Couldn't prepare the config", error)
            return
        }
        #else
        // Only the type-check harness lacks CryptoKit; every iOS SDK has it.
        showError("Couldn't prepare the config", CocoaError(.featureUnsupported))
        return
        #endif
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Ghosted-loopback.conf")
        do {
            try config.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            showError("Couldn't prepare the config", error)
            return
        }
        guard let presenter else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad presents share sheets as popovers and crashes without an anchor.
        sheet.popoverPresentationController?.sourceView = presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                                                 y: presenter.view.bounds.midY,
                                                                 width: 0, height: 0)
        presenter.present(sheet, animated: true)
    }

    /// Opens the WireGuard app's App Store page.
    func openWireGuardInAppStore() {
        if let url = URL(string: "https://apps.apple.com/app/wireguard/id1441195209") {
            UIApplication.shared.open(url)
        }
    }

    // MARK: Errors

    private func showError(_ title: String, _ error: Error) {
        let alert = UIAlertController(title: title,
                                      message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter?.present(alert, animated: true)
    }
}
#endif
