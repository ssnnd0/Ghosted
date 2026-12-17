// Settings > Car: pick the 3D car shown on the Drive map, or import one of your own. iOS-only.

#if os(iOS)
import GhostedCore
import SceneKit
import UIKit
import UniformTypeIdentifiers

@MainActor
final class CarPickerViewController: UITableViewController, UIDocumentPickerDelegate {

    private enum Section: Int, CaseIterable { case builtIn, imported, orientation }

    private let model: AppModel
    private let stage = CarStage(orthographicScale: 3.3)
    private var imported: [String] = []

    init(model: AppModel) {
        self.model = model
        super.init(style: .insetGrouped)
        title = "Car"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        // A turntable preview in the simulated car's red, on top of the list.
        let header = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let preview = stage.makeView(frame: header.bounds)
        preview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        preview.isPlaying = true
        header.addSubview(preview)
        tableView.tableHeaderView = header
        stage.setElevation(mapPitch: 40)
        stage.spin()
        showCurrent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        imported = model.carStore.list()
        tableView.reloadData()
        showCurrent()
    }

    private func showCurrent() {
        stage.show(model.carChoice, paint: Theme.simulated, store: model.carStore, quarterTurns: model.carQuarterTurns)
    }

    private func choose(_ choice: CarChoice) {
        model.carChoice = choice
        stage.spin()
        Haptics.tick()
        reload()
    }

    private var customSelected: Bool {
        if case .custom = model.carChoice { return true }
        return false
    }

    // MARK: - Data source

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .builtIn: return "Built-in"
        case .imported: return "Your models"
        case .orientation, .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .builtIn:
            return "Shown on the Drive map for both positions: red is the simulated one, blue is your real one."
        case .imported:
            return "Import a 3D model of any car as .usdz, .scn, .dae or .obj. It is scaled to car size and kept on this iPhone. " +
                "Swipe a model to remove it."
        case .orientation, .none:
            return customSelected ? "If the car drives sideways or backwards, turn it until its front points up the screen." : nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .builtIn: return CarModel.allCases.count
        case .imported: return imported.count + 1
        case .orientation: return customSelected ? 1 : 0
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
        cell.accessoryType = .none
        cell.selectionStyle = .default
        cell.accessibilityTraits = .button

        switch Section(rawValue: indexPath.section) {
        case .builtIn:
            let style = CarModel.allCases[indexPath.row]
            content.text = style.displayName
            content.secondaryText = style.detail
            content.image = Tile.image(style.symbol, Theme.simulated)
            if model.carChoice == .builtIn(style) { cell.accessoryType = .checkmark }
        case .imported where indexPath.row < imported.count:
            let name = imported[indexPath.row]
            content.text = CarChoice.title(forFile: name)
            content.secondaryText = (name as NSString).pathExtension.uppercased() + " model"
            content.image = Tile.image("cube.fill", .systemIndigo)
            if model.carChoice == .custom(fileName: name) { cell.accessoryType = .checkmark }
        case .imported:
            content.text = "Import a model…"
            content.textProperties.color = Theme.route
            content.image = Tile.image("square.and.arrow.down.fill", Theme.route)
        case .orientation:
            content.text = "Turn model 90°"
            content.secondaryText = "\(model.carQuarterTurns * 90)° from the file's own direction"
            content.textProperties.color = Theme.route
            content.image = Tile.image("rotate.right.fill", .systemGray)
        case .none:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    // MARK: - Selection

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .builtIn:
            choose(.builtIn(CarModel.allCases[indexPath.row]))
        case .imported where indexPath.row < imported.count:
            choose(.custom(fileName: imported[indexPath.row]))
        case .imported:
            let types = CarChoice.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        case .orientation:
            model.carQuarterTurns += 1
            stage.holdFront()   // a turning preview would make "front points up" impossible to judge
            Haptics.tick()
            reload()
        case .none:
            break
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .imported && indexPath.row < imported.count
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
                            forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete, indexPath.row < imported.count else { return }
        let name = imported[indexPath.row]
        if model.carChoice == .custom(fileName: name) { model.carChoice = .default }
        model.carStore.remove(name)
        Haptics.tap()
        reload()
    }

    // MARK: - Import

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let name = try model.carStore.importFile(at: url)
            guard let stored = model.carStore.url(for: name), CarSceneBuilder.canLoad(stored) else {
                model.carStore.remove(name)
                Modal.error(from: self, title: "Couldn't open that model",
                            message: "The file imported but has no 3D shape that can be shown. It was not kept.")
                return
            }
            choose(.custom(fileName: name))
            Toast.show("Now driving “\(CarChoice.title(forFile: name))”", symbol: "car.side.fill", in: view)
        } catch {
            Modal.error(from: self, title: "Couldn't import the model",
                        message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }
}
#endif
