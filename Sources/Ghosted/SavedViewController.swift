// Saved pins and favourite paths. iOS-only.

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import GhostedCore

/// Two lists in one table: pins (single places) and paths (saved routes). Tapping a row offers
/// the ways to use it; the map screen does the actual moving.
@MainActor
final class SavedViewController: UITableViewController, UIDocumentPickerDelegate {

    enum Action {
        /// Move to a pin in the given mode.
        case go(LocationMode, Coordinate, label: String)
        /// Replay a saved path in the given mode.
        case replay(SavedRoute, LocationMode)
    }

    private enum Section: Int, CaseIterable { case pins, paths, scheduled }

    private let model: AppModel
    private let onAction: (Action) -> Void
    private var pins: [SavedLocation] = []
    private var paths: [SavedRoute] = []
    private var trips: [ScheduledTrip] = []
    /// Set when some saved path files could not be read, so an empty list is not mistaken for none saved.
    private var readWarning: String?

    init(model: AppModel, onAction: @escaping (Action) -> Void) {
        self.model = model
        self.onAction = onAction
        super.init(style: .insetGrouped)
        title = "Saved"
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
        model.observePlaces(self) { [weak self] in self?.reload() }
        model.observeSchedule(self) { [weak self] in self?.reload() }
    }

    private func reload() {
        pins = model.places.nearest(to: model.currentOrigin)
        paths = model.paths.allOrEmpty().sorted { $0.createdAt > $1.createdAt }
        trips = model.schedule.items
        readWarning = model.paths.lastReadWarning
        // Dissolve rather than snap when a pin is added, removed or a trip fires.
        Theme.crossfade(tableView, duration: 0.2) { self.tableView.reloadData() }
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .pins: return "Pins"
        case .paths: return "Favourite paths"
        default: return "Scheduled trips"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .pins:
            return pins.isEmpty ? "Touch and hold the map to drop a pin, then save it." : nil
        case .scheduled:
            return trips.isEmpty
                ? "Touch and hold the map or tap a pin, then choose Schedule a trip. You get a reminder at the time."
                : "Trips start when Ghosted is open at their time, up to 15 minutes late."
        default:
            if let readWarning { return readWarning }
            return paths.isEmpty
                ? "Plan a route and tap the bookmark to keep it, or import a GPX track."
                : "Replaying starts at the path's first point."
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .pins: return pins.count
        case .paths: return paths.count + 1   // +1: import row
        default: return trips.count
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
        cell.selectionStyle = .default
        cell.accessibilityTraits = .button

        if Section(rawValue: indexPath.section) == .pins {
            let pin = pins[indexPath.row]
            content.text = pin.name
            content.secondaryText = "\(pin.resolvedKind.title) · \(Format.coordinate(pin.coordinate))"
            content.image = UIImage(systemName: pin.resolvedKind.symbol)
            content.imageProperties.tintColor = MapStyle.pinColor(pin.resolvedKind)
        } else if Section(rawValue: indexPath.section) == .scheduled {
            let trip = trips[indexPath.row]
            content.text = trip.name
            content.secondaryText = "\(trip.mode.title) · \(trip.startAt.formatted(date: .abbreviated, time: .shortened))"
            content.image = UIImage(systemName: "clock.fill")
            content.imageProperties.tintColor = Theme.route
        } else if indexPath.row < paths.count {
            let path = paths[indexPath.row]
            content.text = path.name
            let mode = path.mode.flatMap(LocationMode.init(rawValue:))
            content.secondaryText = [mode?.title, path.summary].compactMap { $0 }.joined(separator: " · ")
            content.image = UIImage(systemName: mode?.symbol ?? "point.topleft.down.to.point.bottomright.curvepath")
            content.imageProperties.tintColor = Theme.route
        } else {
            content.text = "Import a GPX file…"
            content.secondaryText = "Track, route or waypoints"
            content.image = UIImage(systemName: "square.and.arrow.down")
            content.imageProperties.tintColor = Theme.route
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if Section(rawValue: indexPath.section) == .pins {
            presentPinMenu(pins[indexPath.row])
        } else if Section(rawValue: indexPath.section) == .scheduled {
            presentTripMenu(trips[indexPath.row])
        } else if indexPath.row < paths.count {
            presentPathMenu(paths[indexPath.row])
        } else {
            let types: [UTType] = [UTType(filenameExtension: "gpx") ?? .xml, .xml]
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    // MARK: Swipe to delete

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        switch Section(rawValue: indexPath.section) {
        case .pins: return indexPath.row < pins.count
        case .scheduled: return indexPath.row < trips.count
        default: return indexPath.row < paths.count   // not the import row
        }
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
                            forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete, self.tableView(tableView, canEditRowAt: indexPath) else { return }
        switch Section(rawValue: indexPath.section) {
        case .pins:
            model.deletePlace(id: pins[indexPath.row].id)
        case .scheduled:
            model.cancelTrip(id: trips[indexPath.row].id)
        default:
            do {
                try model.deletePath(named: paths[indexPath.row].name)
            } catch {
                showError("Couldn't delete the path", error)
                return
            }
            reload()
        }
        Haptics.tap()
    }

    // MARK: Menus

    private func presentPinMenu(_ pin: SavedLocation) {
        var rows: [Modal.Row] = LocationMode.allCases.map { mode in
            Modal.Row(title: "\(mode.title) here", symbol: mode.symbol) { [weak self] in
                self?.dismiss(animated: true) { self?.onAction(.go(mode, pin.coordinate, label: pin.name)) }
            }
        }
        rows.append(Modal.Row(title: "Change icon…", symbol: "paintpalette.fill", tint: .systemIndigo) { [weak self] in
            self?.presentKindMenu(pin)
        })
        rows.append(Modal.Row(title: "Delete pin", symbol: "trash.fill", destructive: true) { [weak self] in
            self?.model.deletePlace(id: pin.id)
        })
        Modal.menu(from: self, symbol: pin.resolvedKind.symbol, tint: MapStyle.pinColor(pin.resolvedKind),
                   title: pin.name, message: Format.coordinate(pin.coordinate), rows: rows)
    }

    private func presentTripMenu(_ trip: ScheduledTrip) {
        Modal.confirm(from: self, symbol: "calendar.badge.clock", title: trip.name,
                      message: trip.startAt.formatted(date: .complete, time: .shortened),
                      actions: [
                        Modal.Action(title: "Cancel this trip", symbol: "trash.fill", style: .destructive) { [weak self] in
                            self?.model.cancelTrip(id: trip.id)
                        },
                        Modal.Action(title: "Keep", style: .cancel) {},
                      ])
    }

    private func presentKindMenu(_ pin: SavedLocation) {
        let rows = PinKind.allCases.map { kind in
            Modal.Row(title: kind.title, symbol: kind.symbol, tint: MapStyle.pinColor(kind)) { [weak self] in
                self?.model.setKind(kind, forPlace: pin.id)
            }
        }
        Modal.menu(from: self, symbol: "paintpalette.fill", tint: .systemIndigo, title: "Icon for \(pin.name)",
                   message: nil, rows: rows)
    }

    private func presentPathMenu(_ path: SavedRoute) {
        let saved = path.mode.flatMap(LocationMode.init(rawValue:))
        // The mode it was saved with comes first; any path can be replayed at any pace.
        let all: [LocationMode] = [.walk, .drive, .fly]
        let modes = saved.map { first in [first] + all.filter { $0 != first } } ?? all
        var rows: [Modal.Row] = modes.map { mode in
            let suffix = mode == saved ? " (saved)" : ""
            return Modal.Row(title: "Replay: \(mode.title)\(suffix)", symbol: mode.symbol) { [weak self] in
                self?.dismiss(animated: true) { self?.onAction(.replay(path, mode)) }
            }
        }
        rows.append(Modal.Row(title: "Delete path", symbol: "trash.fill", destructive: true) { [weak self] in
            do {
                try self?.model.deletePath(named: path.name)
            } catch {
                self?.showError("Couldn't delete the path", error)
            }
        })
        Modal.menu(from: self, symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", tint: Theme.route,
                   title: path.name, message: path.summary, rows: rows)
    }

    // MARK: GPX import

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let rows = [LocationMode.walk, .drive, .fly].map { mode in
            Modal.Row(title: mode.title, symbol: mode.symbol) { [weak self] in self?.importGPX(url, as: mode) }
        }
        Modal.menu(from: self, symbol: "doc.badge.gearshape.fill", tint: Theme.route, title: "Replay this track as…",
                   message: "A GPX file doesn't say how it was travelled.", rows: rows)
    }

    private func importGPX(_ url: URL, as mode: LocationMode) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let name = try await self.model.importGPX(from: url, mode: mode)
                Haptics.success()
                Toast.show("Saved “\(name)”", in: self.view)
            } catch {
                self.showError("Couldn't import the file", error)
            }
        }
    }

    private func showError(_ title: String, _ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        Modal.error(from: self, title: title, message: message)
    }
}
#endif
