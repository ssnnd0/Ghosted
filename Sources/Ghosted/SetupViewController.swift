// The Setup tab: runtime checklist, camera data, routing and alerts, privacy. iOS-only.

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import GhostedCore

@MainActor
final class SetupViewController: UITableViewController, UIDocumentPickerDelegate {

    private enum Section: Int, CaseIterable {
        case device, cameras, routing, privacy

        var title: String {
            switch self {
            case .device: return "This iPhone"
            case .cameras: return "Camera data"
            case .routing: return "Routing and alerts"
            case .privacy: return "Privacy & data"
            }
        }
    }

    private enum RoutingRow: Int, CaseIterable { case service, buffer, alertDistance, voice }

    private let model: AppModel
    private var checks: [RuntimeContractCheck] = []

    private var privacyLines: [(symbol: String, title: String, detail: String)] {
        [
            ("person.crop.circle.badge.xmark", "No account", "Ghosted has no sign-in and no analytics."),
            ("arrow.triangle.turn.up.right.diamond", "Routing requests",
             "Start and end points go to \(model.routingHost) to plan routes."),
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
        title = "Setup"
        tabBarItem = UITabBarItem(title: "Setup", image: UIImage(systemName: "gearshape"),
                                  selectedImage: UIImage(systemName: "gearshape.fill"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationController?.navigationBar.prefersLargeTitles = true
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

    func scrollToTop() {
        loadViewIfNeeded()
        tableView.scrollToRow(at: IndexPath(row: 0, section: Section.device.rawValue), at: .top, animated: true)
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
            return RuntimeContractAudit.summary(overrides: model.contractOverrides)
        case .cameras:
            return "Export cameras from DeFlock as GeoJSON, then import the file here. " +
                "Camera data is crowdsourced and incomplete."
        case .routing:
            return "A wider buffer avoids more cameras but can add detours. " + (model.settings.configurationWarning ?? "")
        case .privacy, .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .device: return checks.count
        case .cameras: return 2
        case .routing: return RoutingRow.allCases.count
        case .privacy: return privacyLines.count
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.font = Theme.font(.footnote, .medium)
        content.secondaryTextProperties.font = Theme.font(.caption1)
        content.secondaryTextProperties.color = .secondaryLabel
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none

        switch Section(rawValue: indexPath.section) {
        case .device:
            let check = checks[indexPath.row]
            content.text = check.title
            // Status is spelled out, never colour alone.
            content.secondaryText = "\(check.status.rawValue) · \(check.detail)"
            let (symbol, tint) = Self.style(check.status)
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = tint
        case .cameras:
            if indexPath.row == 0 {
                content.text = model.hasCameras
                    ? Format.count(model.cameras.count, "camera") + " loaded"
                    : "No camera data"
                content.secondaryText = model.hasCameras
                    ? "Avoidance and proximity alerts are on."
                    : "Camera avoidance and alerts are off."
                content.image = UIImage(systemName: model.hasCameras ? "video.fill" : "video.slash")
                content.imageProperties.tintColor = model.hasCameras ? Theme.camera : .secondaryLabel
            } else {
                content.text = "Import GeoJSON…"
                content.textProperties.color = Theme.route
                content.image = UIImage(systemName: "square.and.arrow.down")
                content.imageProperties.tintColor = Theme.route
                cell.selectionStyle = .default
                cell.accessibilityTraits = .button
            }
        case .routing:
            configureRouting(cell, &content, row: RoutingRow(rawValue: indexPath.row))
        case .privacy:
            let line = privacyLines[indexPath.row]
            content.text = line.title
            content.secondaryText = line.detail
            content.image = UIImage(systemName: line.symbol)
            content.imageProperties.tintColor = .secondaryLabel
        case .none:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    private func configureRouting(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration,
                                  row: RoutingRow?) {
        let settings = model.settings
        switch row {
        case .service:
            content.text = "Routing service"
            content.secondaryText = model.routingHost
            content.image = UIImage(systemName: "server.rack")
        case .buffer:
            content.text = "Camera buffer"
            content.secondaryText = "\(Int(settings.avoidanceRadiusMeters)) m around each camera"
            content.image = UIImage(systemName: "circle.dashed")
            cell.accessoryView = stepper(value: settings.avoidanceRadiusMeters, label: "Camera buffer") { [weak self] v in
                self?.model.update { $0.avoidanceRadiusMeters = v }
            }
        case .alertDistance:
            content.text = "Alert distance"
            content.secondaryText = "Warn \(Int(settings.alertRadiusMeters)) m before a camera"
            content.image = UIImage(systemName: "bell.badge")
            cell.accessoryView = stepper(value: settings.alertRadiusMeters, label: "Alert distance") { [weak self] v in
                self?.model.update { $0.alertRadiusMeters = v }
            }
        case .voice:
            content.text = "Spoken alerts"
            content.secondaryText = "Haptics play either way."
            content.image = UIImage(systemName: "speaker.wave.2")
            let toggle = UISwitch()
            toggle.isOn = settings.speakAlerts
            toggle.accessibilityLabel = "Spoken alerts"
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                self?.model.update { $0.speakAlerts = toggle.isOn }
            }, for: .valueChanged)
            cell.accessoryView = toggle
        case .none:
            break
        }
        content.imageProperties.tintColor = Theme.route
    }

    private func stepper(value: Double, label: String, _ changed: @escaping @MainActor (Double) -> Void) -> UIStepper {
        let s = UIStepper()
        s.minimumValue = AppSettings.radiusRange.lowerBound
        s.maximumValue = AppSettings.radiusRange.upperBound
        s.stepValue = 25
        s.value = value
        s.accessibilityLabel = label
        s.addAction(UIAction { [weak self, weak s] _ in
            guard let s else { return }
            changed(s.value)
            self?.tableView.reloadSections(IndexSet(integer: Section.routing.rawValue), with: .none)
        }, for: .valueChanged)
        return s
    }

    private static func style(_ status: RuntimeContractStatus) -> (String, UIColor) {
        switch status {
        case .ready: return ("checkmark.circle.fill", .systemGreen)
        case .pending: return ("clock", .secondaryLabel)
        case .warning: return ("exclamationmark.triangle.fill", .systemOrange)
        case .blocked: return ("xmark.octagon.fill", .systemRed)
        }
    }

    // MARK: - Import

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .cameras, indexPath.row == 1 else { return }
        let types: [UTType] = [UTType(filenameExtension: "geojson") ?? .json, .json]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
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
#endif
