// Settings: this iPhone's connection, camera data, driving options, privacy, about. iOS-only.
// Opens as a sheet from the gear on the map. Layout follows iOS Settings: inset grouped rows
// with coloured icon tiles and plain-language status badges.

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import GhostedCore

@MainActor
final class SetupViewController: UITableViewController, UIDocumentPickerDelegate {

    private enum Section: Int, CaseIterable {
        case device, requirements, cameras, driving, appIcon, privacy, about

        var title: String? {
            switch self {
            case .device: return nil
            case .requirements: return "Requirements"
            case .cameras: return "Camera data"
            case .driving: return "Driving"
            case .appIcon: return "Appearance"
            case .privacy: return "Privacy & data"
            case .about: return "About"
            }
        }
    }

    private enum DrivingRow: Int, CaseIterable { case buffer, alertDistance, voice, satellite }
    private enum AboutRow: Int, CaseIterable { case version, ios, routing }

    private let model: AppModel
    private var checks: [RuntimeContractCheck] = []
    private var showRequirements = false

    private var privacyLines: [(symbol: String, title: String, detail: String)] {
        [
            ("person.crop.circle.badge.xmark", "No account", "Ghosted has no sign-in and no analytics."),
            ("arrow.triangle.turn.up.right.diamond", "Routing requests",
             "Start and end points, and any detour waypoints, go to \(model.routingHost) to plan routes."),
            ("magnifyingglass", "Place search",
             "Typed place names go to Apple's search. Coordinates and saved places don't."),
            ("internaldrive", "Stored on this iPhone",
             "Camera data, saved places and settings stay on the device."),
            ("location.slash", "Real location",
             "Ending a drive clears the simulated position so other apps see real GPS again."),
        ]
    }

    init(model: AppModel) {
        self.model = model
        super.init(style: .insetGrouped)
        title = "Settings"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        reload()
        model.observePhase(self) { [weak self] _ in self?.reload() }
        model.observeCameras(self) { [weak self] in self?.reload() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    func scrollToPrivacy() {
        loadViewIfNeeded()
        tableView.scrollToRow(at: IndexPath(row: 0, section: Section.privacy.rawValue), at: .top, animated: true)
    }

    private func reload() {
        checks = RuntimeContractAudit.checklist(overrides: model.contractOverrides)
        tableView.reloadData()
    }

    // MARK: - Data source

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .device:
            return "Ghosted moves this iPhone's location through Apple's developer services. " +
                "Ending a drive always restores the real location."
        case .requirements:
            return RuntimeContractAudit.summary(overrides: model.contractOverrides)
        case .cameras:
            return "Export cameras from DeFlock as GeoJSON, then import the file here. " +
                "Camera data is crowdsourced and incomplete."
        case .driving:
            return "A wider buffer avoids more cameras but can add detours. " + (model.routingWarning ?? "")
        case .appIcon, .privacy, .about, .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .device: return 1
        case .requirements: return 1 + (showRequirements ? checks.count : 0)
        case .cameras: return 2
        case .driving: return DrivingRow.allCases.count
        case .appIcon: return 1
        case .privacy: return privacyLines.count
        case .about: return AboutRow.allCases.count
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.font = Theme.font(.footnote, .medium)
        content.secondaryTextProperties.font = Theme.font(.caption1)
        content.secondaryTextProperties.color = .secondaryLabel
        content.imageToTextPadding = 12
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        cell.backgroundConfiguration = nil
        cell.accessibilityTraits = .none

        switch Section(rawValue: indexPath.section) {
        case .device:
            configureDevice(cell, &content)
        case .requirements:
            if indexPath.row == 0 {
                let ready = checks.filter { $0.status == .ready }.count
                content.text = "\(ready) of \(checks.count) ready"
                content.secondaryText = showRequirements ? "Hide details" : "Show what this iPhone needs"
                content.image = Tile.image("checklist", .systemGray)
                cell.accessoryView = chevron(expanded: showRequirements)
                cell.selectionStyle = .default
                cell.accessibilityTraits = .button
            } else {
                let check = checks[indexPath.row - 1]
                content.text = check.title
                content.secondaryText = check.detail
                let style = Self.style(check.status)
                content.image = Tile.image(style.symbol, style.color)
                // Status is spelled out in a badge, never colour alone.
                cell.accessoryView = Badge.make(check.status.rawValue, color: style.color)
            }
        case .cameras:
            if indexPath.row == 0 {
                content.text = model.hasCameras
                    ? Format.count(model.cameras.count, "camera") + " loaded"
                    : "No camera data"
                content.secondaryText = model.hasCameras
                    ? "Avoidance and proximity alerts are on."
                    : "Camera avoidance and alerts are off."
                content.image = Tile.image(model.hasCameras ? "video.fill" : "video.slash.fill",
                                           model.hasCameras ? Theme.camera : .systemGray)
                cell.accessoryView = Badge.make(model.hasCameras ? "On" : "Off",
                                                color: model.hasCameras ? .systemGreen : .systemGray)
            } else {
                content.text = "Import GeoJSON…"
                content.textProperties.color = Theme.route
                content.image = Tile.image("square.and.arrow.down.fill", Theme.route)
                cell.selectionStyle = .default
                cell.accessibilityTraits = .button
            }
        case .driving:
            configureDriving(cell, &content, row: DrivingRow(rawValue: indexPath.row))
        case .appIcon:
            content.text = "App icon"
            content.secondaryText = AppIconViewController.currentTitle
            content.image = Tile.image("app.badge.fill", Theme.route)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case .privacy:
            let line = privacyLines[indexPath.row]
            content.text = line.title
            content.secondaryText = line.detail
            content.image = Tile.image(line.symbol, .systemGray)
        case .about:
            content = UIListContentConfiguration.valueCell()
            content.textProperties.font = Theme.font(.footnote, .medium)
            content.secondaryTextProperties.font = Theme.digits(.footnote)
            switch AboutRow(rawValue: indexPath.row) {
            case .version: content.text = "Version"; content.secondaryText = model.appVersion
            case .ios: content.text = "iOS"; content.secondaryText = UIDevice.current.systemVersion
            case .routing: content.text = "Routing service"; content.secondaryText = model.routingHost
            case .none: break
            }
        case .none:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    /// The one row that matters most: is this iPhone ready to move its location? Tinted by
    /// status, and it opens the connect guide.
    private func configureDevice(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration) {
        let title: String, detail: String, symbol: String, color: UIColor, badge: String
        switch model.session.phase {
        case .ready:
            (title, detail, symbol, color, badge) = ("Connected", "Location channel open. Nothing to do.",
                                                     "checkmark", .systemGreen, "Ready")
        case .starting:
            (title, detail, symbol, color, badge) = ("Connecting…", "Checking the VPN, pairing file and disk image.",
                                                     "arrow.triangle.2.circlepath", .systemBlue, "Wait")
        case .failed(let why):
            (title, detail, symbol, color, badge) = ("Can't connect", why, "exclamationmark", .systemRed, "Fix")
        case .idle:
            (title, detail, symbol, color, badge) = ("This iPhone", "Connects when you start a drive. Tap to check now.",
                                                     "iphone", .systemOrange, "Set up")
        }
        content.text = title
        content.secondaryText = detail
        content.textProperties.font = Theme.font(.subheadline, .semibold)
        content.image = Tile.image(symbol, color)
        var background = UIBackgroundConfiguration.listGroupedCell()
        background.backgroundColor = color.withAlphaComponent(0.14)
        cell.backgroundConfiguration = background
        cell.accessoryView = Badge.make(badge, color: color)
        cell.selectionStyle = .default
        cell.accessibilityTraits = .button
    }

    private func configureDriving(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration,
                                  row: DrivingRow?) {
        let settings = model.settings
        switch row {
        case .buffer:
            content.text = "Camera buffer"
            content.secondaryText = "\(Int(settings.avoidanceRadiusMeters)) m around each camera"
            content.image = Tile.image("circle.dashed", Theme.camera)
            cell.accessoryView = stepper(value: settings.avoidanceRadiusMeters, label: "Camera buffer", cell: cell,
                                         subtitle: { "\(Int($0)) m around each camera" }) { [weak self] v in
                self?.model.update { $0.avoidanceRadiusMeters = v }
            }
        case .alertDistance:
            content.text = "Alert distance"
            content.secondaryText = "Warn \(Int(settings.alertRadiusMeters)) m before a camera"
            content.image = Tile.image("bell.badge.fill", .systemRed)
            cell.accessoryView = stepper(value: settings.alertRadiusMeters, label: "Alert distance", cell: cell,
                                         subtitle: { "Warn \(Int($0)) m before a camera" }) { [weak self] v in
                self?.model.update { $0.alertRadiusMeters = v }
            }
        case .voice:
            content.text = "Spoken alerts"
            content.secondaryText = "Says the distance to each camera. Haptics play either way."
            content.image = Tile.image("speaker.wave.2.fill", .systemPink)
            cell.accessoryView = toggle(settings.speakAlerts, label: "Spoken alerts") { [weak self] on in
                self?.model.update { $0.speakAlerts = on }
            }
        case .satellite:
            content.text = "Satellite map"
            content.secondaryText = "Satellite imagery with road names on the map."
            content.image = Tile.image("globe.americas.fill", .systemTeal)
            cell.accessoryView = toggle(model.satelliteMap, label: "Satellite map") { [weak self] on in
                self?.model.satelliteMap = on
            }
        case .none:
            break
        }
    }

    private func toggle(_ isOn: Bool, label: String, _ changed: @escaping @MainActor (Bool) -> Void) -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.accessibilityLabel = label
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle else { return }
            changed(toggle.isOn)
        }, for: .valueChanged)
        return toggle
    }

    /// Updates its own row's subtitle in place: reloading the section would replace the stepper
    /// while it is tracking a press-and-hold.
    private func stepper(value: Double, label: String, cell: UITableViewCell,
                         subtitle: @escaping @MainActor (Double) -> String,
                         _ changed: @escaping @MainActor (Double) -> Void) -> UIStepper {
        let s = UIStepper()
        s.minimumValue = AppSettings.radiusRange.lowerBound
        s.maximumValue = AppSettings.radiusRange.upperBound
        s.stepValue = 25
        s.value = value
        s.accessibilityLabel = label
        s.addAction(UIAction { [weak s, weak cell] _ in
            guard let s else { return }
            changed(s.value)
            if let cell, var content = cell.contentConfiguration as? UIListContentConfiguration {
                content.secondaryText = subtitle(s.value)
                cell.contentConfiguration = content
            }
        }, for: .valueChanged)
        return s
    }

    private func chevron(expanded: Bool) -> UIImageView {
        let v = UIImageView(image: UIImage(systemName: expanded ? "chevron.up" : "chevron.down"))
        v.tintColor = .tertiaryLabel
        return v
    }

    private static func style(_ status: RuntimeContractStatus) -> (symbol: String, color: UIColor) {
        switch status {
        case .ready: return ("checkmark", .systemGreen)
        case .pending: return ("clock", .systemGray)
        case .warning: return ("exclamationmark.triangle.fill", .systemOrange)
        case .blocked: return ("xmark", .systemRed)
        }
    }

    // MARK: - Selection

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .device:
            navigationController?.pushViewController(ConnectGuideViewController(model: model), animated: true)
        case .requirements where indexPath.row == 0:
            showRequirements.toggle()
            tableView.reloadSections(IndexSet(integer: Section.requirements.rawValue), with: .automatic)
        case .appIcon:
            navigationController?.pushViewController(AppIconViewController(), animated: true)
        case .cameras where indexPath.row == 1:
            let types: [UTType] = [UTType(filenameExtension: "geojson") ?? .json, .json]
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        default:
            break
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let count = try model.importCameras(from: url)
            Toast.show("Imported \(Format.count(count, "camera"))", in: view)
        } catch {
            let alert = UIAlertController(title: "Couldn't import cameras",
                                          message: (error as? LocalizedError)?.errorDescription ?? "\(error)",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
        reload()
    }
}

/// Step-by-step help for getting this iPhone ready, with a live Check connection button.
/// Built from the requirements list so the guide and the checklist cannot disagree.
@MainActor
final class ConnectGuideViewController: UIViewController, UIDocumentPickerDelegate {
    private let model: AppModel
    private enum ImportKind { case pairing, diskImage }
    private var importKind: ImportKind?
    private let stack = UIStackView()
    private var tunnelStatusLabel: UILabel?
    private var tunnelPoll: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        title = "Connect this iPhone"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
        model.observePhase(self) { [weak self] _ in self?.render() }
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The tunnel handshake happens in another app, so poll the responder's status while visible.
        tunnelPoll?.cancel()
        tunnelPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tunnelStatusLabel?.text = self.model.session.tunnelStatus
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        tunnelPoll?.cancel()
        tunnelPoll = nil
    }

    private func render() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let icon = UIImageView(image: Tile.image("iphone.radiowaves.left.and.right", Theme.route, size: 56))
        icon.contentMode = .center
        stack.addArrangedSubview(icon)
        let heading = Theme.label("Set up once, then just drive", .title3, .bold)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        stack.addArrangedSubview(heading)
        let body = Theme.label("Ghosted needs these on this iPhone. Import the two files below, set up the " +
                               "WireGuard tunnel, then check the connection.", .footnote, color: .secondaryLabel)
        body.textAlignment = .center
        stack.addArrangedSubview(body)

        let checks = RuntimeContractAudit.checklist(overrides: model.contractOverrides)
        for (i, check) in checks.enumerated() {
            let done = check.status == .ready
            stack.addArrangedSubview(infoRow(symbol: done ? "checkmark.circle.fill" : "\(i + 1).circle",
                                             tint: done ? .systemGreen : Theme.route,
                                             title: check.title + (done ? " · Ready" : ""),
                                             detail: check.requirement))
        }

        stack.addArrangedSubview(Theme.label("Files from your computer", .headline, .semibold))
        let pairingSaved = (try? PairingStore.load()) != nil
        stack.addArrangedSubview(Theme.label(pairingSaved ? "Pairing file: saved on this iPhone."
                                                          : "Pairing file: not imported yet.",
                                             .caption1, color: .secondaryLabel))
        stack.addArrangedSubview(Theme.button("Import pairing file…", symbol: "key.fill",
                                              kind: pairingSaved ? .tinted : .primary) { [weak self] in
            self?.pickFile(.pairing)
        })
        let ddiNames = (try? FileManager.default.contentsOfDirectory(atPath: SpoofingSession.ddiDirectory.path)) ?? []
        let ddiMissing = DiskImageFolderCheck.missing(from: ddiNames)
        stack.addArrangedSubview(Theme.label(ddiMissing.isEmpty ? "Disk image: all 3 files are on this iPhone."
                                                                : "Disk image: \(3 - ddiMissing.count) of 3 files imported.",
                                             .caption1, color: .secondaryLabel))
        stack.addArrangedSubview(Theme.button("Choose disk image folder…", symbol: "externaldrive.fill",
                                              kind: ddiMissing.isEmpty ? .tinted : .primary) { [weak self] in
            self?.pickFile(.diskImage)
        })

        stack.addArrangedSubview(Theme.label("Loopback VPN app", .headline, .semibold))
        for app in LoopbackVPNApp.allCases {
            let note = app == .wireGuard ? " (use this)" : " (removed from the App Store)"
            stack.addArrangedSubview(infoRow(symbol: "network", tint: Theme.route,
                                             title: app.displayName + note,
                                             detail: app.setupSteps.joined(separator: " ")))
        }
        let tunnelLabel = Theme.label(model.session.tunnelStatus, .caption1, color: .secondaryLabel)
        tunnelStatusLabel = tunnelLabel
        stack.addArrangedSubview(tunnelLabel)
        stack.addArrangedSubview(Theme.button("Share WireGuard config", symbol: "square.and.arrow.up",
                                              kind: .tinted) { [weak self] in
            self?.shareWireGuardConfig()
        })

        let phase = model.session.phase
        if case .failed(let why) = phase {
            stack.addArrangedSubview(infoRow(symbol: "exclamationmark.triangle.fill", tint: Theme.danger,
                                             title: "Last check failed", detail: why))
        }
        switch phase {
        case .ready:
            stack.addArrangedSubview(Theme.button("Disconnect", symbol: "xmark.circle", kind: .plain) { [weak self] in
                guard let self else { return }
                Task { await self.model.session.stop() }
            })
            stack.addArrangedSubview(Theme.label("Connected. Disconnecting restores the real location.",
                                                 .caption1, color: .secondaryLabel))
        case .starting:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            stack.addArrangedSubview(spinner)
        case .idle, .failed:
            stack.addArrangedSubview(Theme.button("Check connection", symbol: "bolt.horizontal.circle",
                                                  kind: .primary) { [weak self] in
                guard let self else { return }
                Task { await self.model.session.start() }
            })
        }
    }
}

extension ConnectGuideViewController {
    private func pickFile(_ kind: ImportKind) {
        importKind = kind
        let types: [UTType] = kind == .pairing ? [.data] : [.folder]
        // A copy for the pairing file (one small file); in place for the folder, so its files can be copied.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: kind == .pairing)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let kind = importKind else { return }
        importKind = nil
        switch kind {
        case .pairing: importPairingFile(from: url)
        case .diskImage: importDiskImage(from: url)
        }
    }

    private func importPairingFile(from url: URL) {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            try PairingFileCheck.validate(data)
            try PairingStore.save(data)
            Toast.show("Pairing file saved", in: view)
        } catch {
            showImportError("Couldn't import the pairing file", error)
        }
        render()
    }

    private struct ImportFailure: LocalizedError {
        let errorDescription: String?
    }

    private func importDiskImage(from folder: URL) {
        let destination = SpoofingSession.ddiDirectory
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        stack.addArrangedSubview(spinner)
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
                    for name in DiskImageFolderCheck.requiredFiles {
                        let target = destination.appendingPathComponent(name)
                        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                        try fm.copyItem(at: folder.appendingPathComponent(name), to: target)
                    }
                }
            }.value
            guard let self else { return }
            switch outcome {
            case .success: Toast.show("Disk image files imported", in: self.view)
            case .failure(let error): self.showImportError("Couldn't import the disk image folder", error)
            }
            self.render()
        }
    }

    private func showImportError(_ title: String, _ error: Error) {
        let alert = UIAlertController(title: title,
                                      message: (error as? LocalizedError)?.errorDescription ?? "\(error)",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    /// Writes a loopback WireGuard config to a temp file and opens the share sheet so it can be
    /// imported into the WireGuard app. The keys are generated once and kept, so re-sharing gives the
    /// same tunnel.
    func shareWireGuardConfig() {
        // The peer key in this config is the one Ghosted's own responder answers with, so the
        // tunnel can only complete its handshake while Ghosted is open.
        let config: String
        #if canImport(CryptoKit)
        do {
            config = try WireGuardIdentity.loopbackConfig()
        } catch {
            showConfigError(error)
            return
        }
        #else
        // Only the type-check harness lacks CryptoKit; every iOS SDK has it.
        showConfigError(CocoaError(.featureUnsupported))
        return
        #endif
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Ghosted-loopback.conf")
        do {
            try config.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            showConfigError(error)
            return
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad presents share sheets as popovers and crashes without an anchor.
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY,
                                                                 width: 0, height: 0)
        present(sheet, animated: true)
    }

    private func showConfigError(_ error: Error) {
        let alert = UIAlertController(title: "Couldn't prepare the config",
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// Rounded coloured square with a white SF Symbol, as in iOS Settings.
@MainActor
enum Tile {
    static func image(_ symbol: String, _ color: UIColor, size: CGFloat = 29) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let glyphConfig = UIImage.SymbolConfiguration(pointSize: size * 0.5, weight: .semibold)
        let glyph = UIImage(systemName: symbol, withConfiguration: glyphConfig)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        return UIGraphicsImageRenderer(size: rect.size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: size * 0.24).fill()
            if let glyph {
                let g = glyph.size
                glyph.draw(in: CGRect(x: (size - g.width) / 2, y: (size - g.height) / 2, width: g.width, height: g.height))
            }
        }
    }
}

/// Small capsule with a status word ("Ready", "Pending"), tinted by status.
@MainActor
enum Badge {
    static func make(_ text: String, color: UIColor) -> UIView {
        let label = Theme.label(text, .caption2, .semibold, color: color, lines: 1)
        label.translatesAutoresizingMaskIntoConstraints = true
        let pill = UIView()
        pill.backgroundColor = color.withAlphaComponent(0.16)
        pill.layer.cornerRadius = 9
        pill.layer.cornerCurve = .continuous
        pill.addSubview(label)
        label.sizeToFit()
        let size = CGSize(width: label.bounds.width + 16, height: max(label.bounds.height + 6, 20))
        pill.frame = CGRect(origin: .zero, size: size)
        label.frame = CGRect(x: 8, y: (size.height - label.bounds.height) / 2,
                             width: label.bounds.width, height: label.bounds.height)
        pill.isAccessibilityElement = true
        pill.accessibilityLabel = text
        return pill
    }
}
#endif
