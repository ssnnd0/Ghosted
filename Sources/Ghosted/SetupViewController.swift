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
        case device, requirements, cameras, avoidance, driving, appIcon, privacy, about

        var title: String? {
            switch self {
            case .device: return nil
            case .requirements: return "Requirements"
            case .cameras: return "Camera data"
            case .avoidance: return "Avoid on routes"
            case .driving: return "Driving"
            case .appIcon: return "Appearance"
            case .privacy: return "Privacy & data"
            case .about: return "About"
            }
        }
    }

    private enum AvoidRow: Int, CaseIterable { case alpr, speedCameras, redLightCameras, tolls, highways, buffer }
    private enum CameraRow: Int, CaseIterable { case status, autoImport, redownload, importFile }
    private enum DrivingRow: Int, CaseIterable { case alertDistance, voice, satellite, traffic, car, liveETA }
    private enum AboutRow: Int, CaseIterable { case version, ios, routing }

    private let model: AppModel
    private var checks: [RuntimeContractCheck] = []
    private var showRequirements = false

    /// The full text of the last connection failure, when it was shortened on screen.
    private var failureText: String? {
        switch model.session.phase {
        case .failed(let why): return why
        // A retry loop's latest error, when it was long enough to be shortened on screen.
        case .starting:
            if let raw = model.session.lastAttemptError, ErrorSummary.isTruncated(raw) { return raw }
            return nil
        default: return nil
        }
    }

    private var privacyLines: [(symbol: String, title: String, detail: String)] {
        [
            ("person.crop.circle.badge.xmark", "No account", "\(AppName.current) has no sign-in and no analytics."),
            ("arrow.triangle.turn.up.right.diamond", "Routing requests",
             "Start and end points, and any detour waypoints, go to \(model.routingHost) to plan routes." +
             (model.walkingHost.map { " Walking routes also go to \($0), which knows footpaths." } ?? "")),
            ("magnifyingglass", "Place search",
             "Typed place names go to Apple's search. Coordinates and saved places don't."),
            ("internaldrive", "Stored on this iPhone",
             "Camera data, saved places, recent destinations and settings stay on the device."),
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
        // Status badges dissolve to their new state instead of flashing as rows are rebuilt.
        Theme.crossfade(tableView, duration: 0.2) { self.tableView.reloadData() }
    }

    // MARK: - Data source

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .device:
            return "\(AppName.current) moves this iPhone's location through Apple's developer services. " +
                "Ending a drive always restores the real location."
        case .requirements:
            return RuntimeContractAudit.summary(overrides: model.contractOverrides)
        case .cameras:
            return "Cameras and toll points are downloaded from OpenStreetMap for the places you travel in " +
                "(this sends the map area, not your name, to overpass-api.de). " + model.hazardStatus + " " +
                "The data is crowdsourced and incomplete. You can also import a DeFlock GeoJSON export."
        case .avoidance:
            return "Camera options keep the route out of a circle around each one. Toll and highway options ask the " +
                "routing service to stay off those roads when it can. Tolls and cameras you can't avoid add their " +
                "delay to the trip time."
        case .driving:
            return "A wider buffer avoids more cameras but can add detours. " + (model.routingWarning ?? "")
        case .appIcon:
            return "The name changes inside the app only. iOS sets the label under the icon when the app is installed " +
                "and can't change it afterwards. iOS shows a notice when the icon changes."
        case .privacy, .about, .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .device: return failureText == nil ? 1 : 2
        case .requirements: return 1 + (showRequirements ? checks.count : 0)
        case .cameras: return CameraRow.allCases.count
        case .avoidance: return AvoidRow.allCases.count
        case .driving: return DrivingRow.allCases.count
        case .appIcon: return 2
        case .privacy: return privacyLines.count + 1   // +1: clear recent destinations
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
        case .device where indexPath.row == 1:
            content.text = "Copy error details"
            content.secondaryText = "Paste it into a message to get help."
            content.textProperties.color = Theme.route
            content.image = Tile.image("doc.on.doc", .systemGray)
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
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
            configureCameras(cell, &content, row: CameraRow(rawValue: indexPath.row))
        case .avoidance:
            configureAvoidance(cell, &content, row: AvoidRow(rawValue: indexPath.row))
        case .driving:
            configureDriving(cell, &content, row: DrivingRow(rawValue: indexPath.row))
        case .appIcon:
            if indexPath.row == 0 {
                content.text = "App name"
                content.secondaryText = AppName.current
                content.image = Tile.image("textformat", .systemIndigo)
            } else {
                content.text = "App icon"
                content.secondaryText = AppIconViewController.currentTitle
                content.image = Tile.image("app.badge.fill", Theme.route)
            }
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case .privacy where indexPath.row == privacyLines.count:
            content.text = "Clear recent destinations"
            content.secondaryText = model.recents.items.isEmpty
                ? "Nothing to clear" : Format.count(model.recents.items.count, "place") + " remembered on this iPhone"
            content.image = Tile.image("clock.arrow.circlepath", .systemGray)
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
            case .routing: content.text = "Routing service"; content.secondaryText = model.routingHost + (model.walkingHost.map { " · walking: \($0)" } ?? "")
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
            (title, detail, symbol, color, badge) = ("Connecting…", "Trying every second (attempt \(model.session.connectAttempt))."
                                                     + (model.session.lastAttemptError.map { " Last failure: \(ErrorSummary.short($0))" } ?? ""),
                                                     "arrow.triangle.2.circlepath", .systemBlue, "Wait")
        case .failed(let why):
            (title, detail, symbol, color, badge) = ("Can't connect", ErrorSummary.short(why), "exclamationmark", .systemRed, "Fix")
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

    private func configureCameras(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration,
                                  row: CameraRow?) {
        let counts = model.hazardCounts
        switch row {
        case .status:
            content.text = model.hasCameras
                ? Format.count(model.cameras.count, "camera or toll point", "cameras and toll points") + " loaded"
                : "No camera data"
            let parts = counts.filter { $0.count > 0 }.map { "\($0.count) \($0.kind.plural)" }
            content.secondaryText = parts.isEmpty ? "Nothing downloaded yet." : parts.joined(separator: ", ")
            content.image = Tile.image(model.hasCameras ? "video.fill" : "video.slash.fill",
                                       model.hasCameras ? Theme.camera : .systemGray)
            cell.accessoryView = Badge.make(model.hasCameras ? "On" : "Off",
                                            color: model.hasCameras ? .systemGreen : .systemGray)
        case .autoImport:
            content.text = "Download automatically"
            content.secondaryText = "Cameras and tolls near you and along each trip, from OpenStreetMap."
            content.image = Tile.image("icloud.and.arrow.down.fill", .systemBlue)
            cell.accessoryView = toggle(model.settings.autoImportHazards, label: "Download automatically") { [weak self] on in
                self?.model.update { $0.autoImportHazards = on }
            }
        case .redownload:
            content.text = "Download this area again"
            content.textProperties.color = Theme.route
            content.image = Tile.image("arrow.clockwise", Theme.route)
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case .importFile:
            content.text = "Import GeoJSON…"
            content.textProperties.color = Theme.route
            content.image = Tile.image("square.and.arrow.down.fill", Theme.route)
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case .none:
            break
        }
    }

    private func configureAvoidance(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration,
                                    row: AvoidRow?) {
        let settings = model.settings
        switch row {
        case .alpr:
            content.text = "ALPR cameras"
            content.secondaryText = "License-plate readers."
            content.image = Tile.image("video.fill", Theme.camera)
            cell.accessoryView = toggle(settings.avoidCameras, label: "Avoid ALPR cameras") { [weak self] on in
                self?.model.update { $0.avoidCameras = on }
            }
        case .speedCameras:
            content.text = "Speed cameras"
            content.secondaryText = "Fixed speed enforcement."
            content.image = Tile.image("speedometer", .systemOrange)
            cell.accessoryView = toggle(settings.avoidSpeedCameras, label: "Avoid speed cameras") { [weak self] on in
                self?.model.update { $0.avoidSpeedCameras = on }
            }
        case .redLightCameras:
            content.text = "Red-light cameras"
            content.secondaryText = "Cameras at signalled junctions."
            content.image = Tile.image("light.beacon.max.fill", .systemRed)
            cell.accessoryView = toggle(settings.avoidRedLightCameras, label: "Avoid red-light cameras") { [weak self] on in
                self?.model.update { $0.avoidRedLightCameras = on }
            }
        case .tolls:
            content.text = "Toll roads"
            content.secondaryText = "Stay off roads that charge."
            content.image = Tile.image("dollarsign.circle.fill", .systemGreen)
            cell.accessoryView = toggle(settings.avoidTolls, label: "Avoid toll roads") { [weak self] on in
                self?.model.update { $0.avoidTolls = on }
            }
        case .highways:
            content.text = "Highways"
            content.secondaryText = "Use ordinary roads where possible."
            content.image = Tile.image("road.lanes", .systemIndigo)
            cell.accessoryView = toggle(settings.avoidHighways, label: "Avoid highways") { [weak self] on in
                self?.model.update { $0.avoidHighways = on }
            }
        case .buffer:
            content.text = "Camera buffer"
            content.secondaryText = "\(Format.localPrecise(settings.avoidanceRadiusMeters)) around each camera"
            content.image = Tile.image("circle.dashed", Theme.camera)
            cell.accessoryView = stepper(value: settings.avoidanceRadiusMeters, label: "Camera buffer", cell: cell,
                                         subtitle: { "\(Format.localPrecise($0)) around each camera" }) { [weak self] v in
                self?.model.update { $0.avoidanceRadiusMeters = v }
            }
        case .none:
            break
        }
    }

    private func configureDriving(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration,
                                  row: DrivingRow?) {
        let settings = model.settings
        switch row {
        case .alertDistance:
            content.text = "Alert distance"
            content.secondaryText = "Warn \(Format.localPrecise(settings.alertRadiusMeters)) before a camera"
            content.image = Tile.image("bell.badge.fill", .systemRed)
            cell.accessoryView = stepper(value: settings.alertRadiusMeters, label: "Alert distance", cell: cell,
                                         subtitle: { "Warn \(Format.localPrecise($0)) before a camera" }) { [weak self] v in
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
        case .traffic:
            content.text = "Show traffic"
            content.secondaryText = "Colours busy roads on the map."
            content.image = Tile.image("car.fill", .systemOrange)
            cell.accessoryView = toggle(model.showsTraffic, label: "Show traffic") { [weak self] on in
                self?.model.showsTraffic = on
            }
        case .car:
            content.text = "Car"
            content.secondaryText = model.carChoice.displayName
            content.image = Tile.image("car.side.fill", Theme.simulated)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case .liveETA:
            content.text = "Live traffic times"
            content.secondaryText = "Asks Apple Maps for today's trip time so arrival times and simulated drives slow down in traffic."
            content.image = Tile.image("clock.badge.exclamationmark.fill", .systemRed)
            cell.accessoryView = toggle(model.liveTrafficETA, label: "Live traffic times") { [weak self] on in
                self?.model.liveTrafficETA = on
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
            Haptics.tick()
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
            Haptics.tick()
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
        case .device where indexPath.row == 1:
            if let text = failureText {
                UIPasteboard.general.string = text
                Haptics.tap()
                Toast.show("Copied", symbol: "doc.on.doc", in: view)
            }
        case .device:
            navigationController?.pushViewController(ConnectGuideViewController(model: model), animated: true)
        case .requirements where indexPath.row == 0:
            showRequirements.toggle()
            tableView.reloadSections(IndexSet(integer: Section.requirements.rawValue), with: .automatic)
        case .driving where indexPath.row == DrivingRow.car.rawValue:
            navigationController?.pushViewController(CarPickerViewController(model: model), animated: true)
        case .privacy where indexPath.row == privacyLines.count:
            model.clearRecents()
            Haptics.tap()
            Toast.show("Recent destinations cleared", symbol: "checkmark.circle.fill", in: view)
            reload()
        case .appIcon where indexPath.row == 0:
            promptAppName()
        case .appIcon:
            navigationController?.pushViewController(AppIconViewController(), animated: true)
        case .cameras where indexPath.row == CameraRow.redownload.rawValue:
            model.redownloadHazardsNearby()
            Haptics.tap()
            Toast.show("Downloading this area…", symbol: "arrow.clockwise", in: view)
            reload()
        case .cameras where indexPath.row == CameraRow.importFile.rawValue:
            let types: [UTType] = [UTType(filenameExtension: "geojson") ?? .json, .json]
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        default:
            break
        }
    }

    private func promptAppName() {
        let home = AppName.homeScreenName
        Modal.prompt(from: self, symbol: "textformat", tint: .systemIndigo, title: "App name",
                     message: "Shown inside the app. The Home Screen label stays “\(home)”: iOS fixes it when the app is installed. " +
                              "Leave this empty to go back to “\(home)”.",
                     placeholder: home, text: AppName.current == home ? "" : AppName.current,
                     confirmTitle: "Rename") { [weak self] name in
            AppName.set(name)
            self?.reload()
            if let self { Toast.show("Now called “\(AppName.current)”", symbol: "textformat", in: self.view) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let count = try model.importCameras(from: url)
            Toast.show("Imported \(Format.count(count, "camera"))", in: view)
        } catch {
            Modal.error(from: self, title: "Couldn't import cameras",
                        message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
        reload()
    }
}

/// Step-by-step help for getting this iPhone ready, with a live Check connection button.
/// Built from the requirements list so the guide and the checklist cannot disagree.
@MainActor
final class ConnectGuideViewController: UIViewController {
    private let model: AppModel
    private lazy var actions: SetupFlowActions = {
        let a = SetupFlowActions(presenter: self, model: model)
        a.onChange = { [weak self] in self?.render() }
        return a
    }()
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
        let body = Theme.label("\(AppName.current) needs these on this iPhone. Import the two files below, set up the " +
                               "WireGuard tunnel, then check the connection.", .footnote, color: .secondaryLabel)
        body.textAlignment = .center
        stack.addArrangedSubview(body)

        stack.addArrangedSubview(Theme.button("Open the setup walkthrough", symbol: "list.number", kind: .tinted) { [weak self] in
            guard let self else { return }
            self.present(OnboardingViewController(model: self.model), animated: true)
        })

        let checks = RuntimeContractAudit.checklist(overrides: model.contractOverrides)
        for (i, check) in checks.enumerated() {
            let done = check.status == .ready
            stack.addArrangedSubview(infoRow(symbol: done ? "checkmark.circle.fill" : "\(i + 1).circle",
                                             tint: done ? .systemGreen : Theme.route,
                                             title: check.title + (done ? " · Ready" : ""),
                                             detail: check.requirement))
        }

        stack.addArrangedSubview(Theme.label("Files from your computer", .headline, .semibold))
        let pairingSaved = actions.pairingSaved
        let pairingFolder = actions.pairingFolderName
        stack.addArrangedSubview(Theme.label(
            (pairingSaved ? "Pairing file: saved on this iPhone." : "Pairing file: not imported yet.")
                + (pairingFolder.map { " Ghosted imports from “\($0)” by itself." } ?? ""),
            .caption1, color: .secondaryLabel))
        stack.addArrangedSubview(Theme.button(pairingFolder == nil ? "Choose pairing folder…" : "Choose a different folder…",
                                              symbol: "folder.fill",
                                              kind: pairingSaved ? .tinted : .primary) { [weak self] in
            self?.actions.pickPairingFolder()
        })
        let ddiMissing = actions.diskImageMissing
        stack.addArrangedSubview(Theme.label(ddiMissing.isEmpty ? "Disk image: all 3 files are on this iPhone."
                                                                : "Disk image: \(3 - ddiMissing.count) of 3 files imported.",
                                             .caption1, color: .secondaryLabel))
        if actions.isDownloadingDiskImage {
            stack.addArrangedSubview(Theme.label(actions.diskImageStatus ?? "Downloading…", .caption1,
                                                 color: .secondaryLabel))
        } else if !ddiMissing.isEmpty {
            stack.addArrangedSubview(Theme.button("Download disk image (about 17 MB)", symbol: "arrow.down.circle.fill",
                                                  kind: .primary) { [weak self] in
                self?.actions.downloadDiskImage()
            })
        }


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
            self?.actions.shareWireGuardConfig()
            // Arm background running after the sheet is up. Starting the audio engine and location
            // updates takes a moment on the main thread and made the tap look frozen.
            DispatchQueue.main.async { try? self?.model.session.holdForTunnelSetup() }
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
