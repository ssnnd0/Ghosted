// The things the user does during setup: choose the pairing folder, let Ghosted download the disk
// image, and hand the WireGuard config to the WireGuard app. Shared by the first-launch
// walkthrough and the Connect screen in Settings, so both behave the same. iOS-only.

#if os(iOS)
import UIKit
import LinkPresentation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import UniformTypeIdentifiers
import UserNotifications
import GhostedCore

@MainActor
final class SetupFlowActions: NSObject, UIDocumentPickerDelegate {
    private weak var presenter: UIViewController?
    private let model: AppModel
    /// Called after anything changes, so the screen can redraw its status.
    var onChange: (@MainActor () -> Void)?

    private var pendingPairingPick = false

    init(presenter: UIViewController, model: AppModel) {
        self.presenter = presenter
        self.model = model
    }

    // MARK: Status

    /// 0...1 while the disk image downloads, nil otherwise.
    private(set) var diskImageProgress: Double?
    private(set) var diskImageStatus: String?
    var isDownloadingDiskImage: Bool { diskImageProgress != nil }

    var pairingSaved: Bool { (try? PairingStore.load()) != nil || PairingStore.loadRemote() != nil }

    /// Name of the chosen pairing folder, or nil if none was chosen.
    var pairingFolderName: String? { PairingFolder.displayName }

    var diskImageMissing: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: SpoofingSession.ddiDirectory.path)) ?? []
        return DiskImageFolderCheck.missing(from: names)
    }

    // MARK: Pickers

    /// Asks for the folder that holds the pairing files. Ghosted remembers it and imports from it by itself.
    func pickPairingFolder() {
        pendingPairingPick = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, pendingPairingPick else { return }
        pendingPairingPick = false
        do {
            try PairingFolder.remember(url)
            let found = PairingFolder.importNow()
            if let view = presenter?.view {
                Toast.show(found.count == 0 ? "Folder saved. No pairing file in it yet."
                                            : "Pairing file imported from the folder", in: view)
            }
        } catch {
            showError("Couldn't use that folder", error)
        }
        onChange?()
    }

    private struct ImportFailure: LocalizedError {
        let errorDescription: String?
    }

    // MARK: Pair on this iPhone (iOS 27, no computer)

    private var onDevicePairing: OnDevicePairing?
    /// What the pairing is waiting for, or its result. Nil when nothing was started.
    private(set) var onDevicePairingStatus: String?
    /// The code to type into Settings while pairing is waiting for it.
    private(set) var onDevicePairingPIN: String?
    var isPairingOnDevice: Bool { onDevicePairing != nil }

    /// Pairs this iPhone with itself through Settings > Developer Mode. Ghosted must stay running
    /// while the user is in Settings, so it holds its background privileges meanwhile, and the code
    /// also arrives as a notification because Settings covers the screen.
    func pairOnThisPhone() {
        guard onDevicePairing == nil else { return }
        let pairing = OnDevicePairing()
        onDevicePairing = pairing
        onDevicePairingPIN = nil
        onDevicePairingStatus = "Starting…"
        try? model.session.holdForTunnelSetup()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        onChange?()
        Task { [weak self] in
            var failure: Error?
            do {
                try await pairing.run(onStatus: { text in
                    Task { @MainActor in self?.onDevicePairingStatus = text; self?.onChange?() }
                }, onPIN: { pin in
                    Task { @MainActor in
                        self?.onDevicePairingPIN = pin
                        self?.onDevicePairingStatus = "Type \(pin) into Settings."
                        self?.postPIN(pin)
                        self?.onChange?()
                    }
                })
            } catch { failure = error }
            guard let self else { return }
            self.onDevicePairing = nil
            self.onDevicePairingPIN = nil
            self.model.session.releaseTunnelHold()
            if let failure, !(failure is CancellationError) {
                let text = (failure as? LocalizedError)?.errorDescription ?? "\(failure)"
                self.onDevicePairingStatus = "Pairing failed: \(text)"
            }
            self.onChange?()
        }
    }

    func cancelPairingOnThisPhone() {
        onDevicePairing?.cancel()
    }

    private func postPIN(_ pin: String) {
        let content = UNMutableNotificationContent()
        content.title = "Pairing code \(pin)"
        content.body = "Type this code into Settings to finish pairing Ghosted."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "ghosted.pairing.pin", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    // MARK: Disk image

    /// Downloads the disk image now (the walkthrough does this on its own; Connect also does it if
    /// the files are still missing). Progress is reported through `onChange`.
    func downloadDiskImage() {
        guard !isDownloadingDiskImage else { return }
        diskImageProgress = 0
        diskImageStatus = "Starting download…"
        onChange?()
        let destination = SpoofingSession.ddiDirectory
        Task { [weak self] in
            var failure: Error?
            do {
                try await DiskImageProvisioner.ensureInstalled(at: destination) { fraction, text in
                    Task { @MainActor in
                        self?.diskImageProgress = fraction
                        self?.diskImageStatus = text
                        self?.onChange?()
                    }
                }
            } catch {
                failure = error
            }
            guard let self else { return }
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
        // An item source with ready-made link metadata stops the share sheet fetching a preview of a
        // ".conf" file it has no type for, which left the screen frozen on a spinner.
        let sheet = UIActivityViewController(activityItems: [WireGuardConfigItem(url: url)],
                                             applicationActivities: nil)
        // iPad presents share sheets as popovers and crashes without an anchor.
        sheet.popoverPresentationController?.sourceView = presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                                                 y: presenter.view.bounds.midY,
                                                                 width: 0, height: 0)
        // The first-launch walkthrough is itself a modal; presenting from a controller that is already
        // presenting something does nothing, so present from the top of the stack.
        var top: UIViewController = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(sheet, animated: true)
    }

    /// Opens the WireGuard app's App Store page.
    func openWireGuardInAppStore() {
        if let url = URL(string: "https://apps.apple.com/app/wireguard/id1441195209") {
            UIApplication.shared.open(url)
        }
    }

    // MARK: Errors

    private func showError(_ title: String, _ error: Error) {
        guard let presenter else { return }
        Modal.error(from: presenter, title: title,
                    message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}
#endif


#if os(iOS)
/// The WireGuard config as a share-sheet item that names its own type and preview, so the sheet
/// opens at once instead of inspecting the file.
private final class WireGuardConfigItem: NSObject, UIActivityItemSource {
    private let url: URL
    init(url: URL) { self.url = url }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { url }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { url }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        "public.data"
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = "Ghosted WireGuard config"
        metadata.originalURL = url
        metadata.url = url
        return metadata
    }
}
#endif
