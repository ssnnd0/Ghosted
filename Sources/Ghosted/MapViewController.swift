// The Map tab: full-bleed map, one bottom sheet for search → route options → details. iOS-only.
// Design: docs/UI-DESIGN.md, screens 1–3; mock docs/ui/final.html.

#if os(iOS)
import MapKit
import UIKit
import GhostedCore

@MainActor
final class MapViewController: UIViewController, MKMapViewDelegate, UITextFieldDelegate {

    private enum Stage {
        case explore
        case plan
        case loading(String)
        case options
        case failed(message: String, offerDemo: Bool, offerSetup: Bool)
    }

    private let model: AppModel
    /// Switches to the Setup tab; `true` scrolls to Privacy & data. Set by the tab controller.
    var openSetup: ((Bool) -> Void)?

    private let map = MKMapView()
    private let sheet = BottomSheetView(frame: .zero)
    private let controls = Theme.panel(cornerRadius: 22)
    private let chips = UIStackView()
    private let privacyPill = Theme.panel(cornerRadius: 15)

    // Route fields live for the whole flow so their text survives stage changes.
    private let fromField = UITextField()
    private let toField = UITextField()

    private var stage: Stage = .explore
    private var options: [ScoredRoute] = []
    private var selected: RouteOptionKind = .lowExposure
    private var origin: Coordinate?
    private var destination: Coordinate?
    private var showCameras = true
    private var showBuffers = true
    private var droppedPin: MKPointAnnotation?
    private var planTask: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        tabBarItem = UITabBarItem(title: "Map", image: UIImage(systemName: "map"),
                                  selectedImage: UIImage(systemName: "map.fill"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildMap()
        buildFloatingControls()
        buildSheet()
        configureFields()
        show(.explore)

        model.observeCameras(self) { [weak self] in
            guard let self else { return }
            self.refreshCameraPins()
            if case .explore = self.stage { self.show(.explore) }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sheet.refreshHeight()
        // Keep the map's attribution and the selected route clear of the sheet.
        map.layoutMargins = UIEdgeInsets(top: 60, left: 8, bottom: sheet.bounds.height + 8, right: 60)
    }

    // MARK: - Layout

    private func buildMap() {
        map.translatesAutoresizingMaskIntoConstraints = false
        map.delegate = self
        MapStyle.configure(map, driving: false)
        view.addSubview(map)
        NSLayoutConstraint.activate([
            map.topAnchor.constraint(equalTo: view.topAnchor),
            map.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            map.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let start = model.lastOrigin
        map.setRegion(MKCoordinateRegion(center: start.cl, latitudinalMeters: 3000, longitudinalMeters: 3000),
                      animated: false)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(mapLongPressed(_:)))
        map.addGestureRecognizer(press)
    }

    private func buildFloatingControls() {
        // Layers and recenter, stacked like Google Maps' round buttons.
        let layers = Theme.roundButton(symbol: "square.3.layers.3d", label: "Switch map style") { [weak self] in
            self?.toggleMapStyle()
        }
        let recenter = Theme.roundButton(symbol: "location", label: "Recenter") { [weak self] in
            self?.recenter()
        }
        let stack = UIStackView(arrangedSubviews: [layers, separator(), recenter])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        controls.contentView.addSubview(stack)
        view.addSubview(controls)

        chips.axis = .horizontal
        chips.spacing = 8
        chips.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(chips)
        rebuildChips()

        let lock = UIImageView(image: UIImage(systemName: "lock.shield"))
        lock.tintColor = .secondaryLabel
        lock.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption2)
        let pillLabel = Theme.label("No account", .caption2, .medium, color: .secondaryLabel, lines: 1)
        let pillRow = UIStackView(arrangedSubviews: [lock, pillLabel])
        pillRow.spacing = 4
        pillRow.alignment = .center
        pillRow.translatesAutoresizingMaskIntoConstraints = false
        privacyPill.contentView.addSubview(pillRow)
        privacyPill.isAccessibilityElement = true
        privacyPill.accessibilityLabel = "No account. Opens Privacy and data in Setup."
        privacyPill.accessibilityTraits = .button
        privacyPill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(privacyTapped)))
        view.addSubview(privacyPill)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: controls.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: controls.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: controls.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: controls.contentView.trailingAnchor),
            controls.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            chips.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            chips.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            chips.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            pillRow.topAnchor.constraint(equalTo: privacyPill.contentView.topAnchor, constant: 6),
            pillRow.bottomAnchor.constraint(equalTo: privacyPill.contentView.bottomAnchor, constant: -6),
            pillRow.leadingAnchor.constraint(equalTo: privacyPill.contentView.leadingAnchor, constant: 10),
            pillRow.trailingAnchor.constraint(equalTo: privacyPill.contentView.trailingAnchor, constant: -10),
            privacyPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
        ])
    }

    private func buildSheet() {
        view.addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            sheet.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            sheet.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            privacyPill.bottomAnchor.constraint(equalTo: sheet.topAnchor, constant: -10),
        ])
        sheet.onDetentChange = { [weak self] detent in
            guard let self else { return }
            // The privacy pill and controls step aside when the sheet takes the screen.
            let hidden = detent == .expanded
            Theme.animate({
                self.privacyPill.alpha = hidden ? 0 : 1
                self.controls.alpha = hidden ? 0 : 1
            })
            if detent == .expanded, case .options = self.stage { self.showDetailsIfNeeded() }
        }
    }

    private func configureFields() {
        for (field, placeholder) in [(fromField, "From: place or lat, lon"), (toField, "To: place or lat, lon")] {
            field.placeholder = placeholder
            field.font = Theme.font(.footnote)
            field.adjustsFontForContentSizeCategory = true
            field.borderStyle = .none
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        }
        fromField.returnKeyType = .next
        toField.returnKeyType = .route
        fromField.text = CoordinateInput.format(model.lastOrigin)
        fromField.accessibilityLabel = "From"
        toField.accessibilityLabel = "To"
    }

    private var satellite = false

    /// Standard (muted) ↔ satellite with labels. Cameras and Buffers are the chips.
    private func toggleMapStyle() {
        satellite.toggle()
        if satellite {
            map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        } else {
            MapStyle.configure(map, driving: false)
        }
    }

    /// Filter chips: Cameras and Buffers toggle layers; saved places start directions.
    private func rebuildChips() {
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func chip(_ title: String, symbol: String, on: Bool, _ action: @escaping @MainActor () -> Void) -> UIButton {
            var config: UIButton.Configuration = on ? .tinted() : .gray()
            config.title = title
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 4
            config.cornerStyle = .capsule
            config.buttonSize = .small
            config.baseForegroundColor = on ? Theme.camera : .label
            config.baseBackgroundColor = on ? Theme.camera : nil
            config.background.visualEffect = UIBlurEffect(style: .systemThinMaterial)
            let b = PressableButton(configuration: config, primaryAction: UIAction { _ in action() })
            b.accessibilityTraits = on ? [.button, .selected] : .button
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            return b
        }
        chips.addArrangedSubview(chip("Cameras", symbol: "video.fill", on: showCameras) { [weak self] in
            guard let self else { return }
            self.showCameras.toggle()
            self.refreshCameraPins()
            self.rebuildChips()
        })
        chips.addArrangedSubview(chip("Buffers", symbol: "circle.dashed", on: showBuffers) { [weak self] in
            guard let self else { return }
            self.showBuffers.toggle()
            self.drawRoutes(animated: false)
            self.rebuildChips()
        })
        for place in model.places.items.prefix(2) {
            chips.addArrangedSubview(chip(place.name, symbol: place.name == "Home" ? "house.fill" : "star.fill",
                                          on: false) { [weak self] in
                self?.directions(to: place.coordinate, label: place.name)
            })
        }
    }

    // MARK: - Stages

    private func show(_ next: Stage) {
        stage = next
        let content: UIView
        var detent: BottomSheetView.Detent
        switch next {
        case .explore:
            content = exploreContent()
            detent = .collapsed
            sheet.collapsedHeight = 150
        case .plan:
            content = planContent(status: nil, busy: false)
            detent = .medium
        case .loading(let message):
            content = planContent(status: message, busy: true)
            detent = .medium
        case .options:
            content = optionsContent()
            detent = .medium
        case .failed(let message, let offerDemo, let offerSetup):
            content = failedContent(message, offerDemo: offerDemo, offerSetup: offerSetup)
            detent = .medium
        }
        if case .explore = next { clearRoutes() }
        sheet.setContent(content, detent: detent)
    }

    private func exploreContent() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10

        // "Where to?" opens the directions form, as the search bar does in Apple Maps.
        var config = UIButton.Configuration.gray()
        config.title = "Where to?"
        config.image = UIImage(systemName: "magnifyingglass")
        config.imagePadding = 8
        config.cornerStyle = .large
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        let search = PressableButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.show(.plan)
            self?.toField.becomeFirstResponder()
        })
        search.contentHorizontalAlignment = .leading
        search.accessibilityLabel = "Search for a destination"
        stack.addArrangedSubview(search)

        stack.addArrangedSubview(sectionHeader("Nearby"))
        if model.places.items.isEmpty {
            stack.addArrangedSubview(infoRow(symbol: "hand.tap", tint: .secondaryLabel,
                                             title: "Touch and hold the map",
                                             detail: "to drop a pin, get directions or save Home."))
        }
        for place in model.places.items.prefix(3) {
            let row = infoRow(symbol: place.name == "Home" ? "house.fill" : "mappin.circle.fill",
                              tint: Theme.route, title: place.name,
                              detail: Format.coordinate(place.coordinate))
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in
                self?.directions(to: place.coordinate, label: place.name)
            })
            stack.addArrangedSubview(row)
        }
        if model.hasCameras {
            let center = map.region.center.ghosted
            let near = model.cameras.query(near: center, radius: 3000)
                .map { Geo.haversine(center, $0.coordinate) }
                .min()
            stack.addArrangedSubview(infoRow(
                symbol: "video.fill", tint: Theme.camera,
                title: Format.count(model.cameras.count, "camera") + " loaded",
                detail: near.map { "Nearest to the map centre: \(Format.distance($0))" }
                    ?? "None within 3 km of the map centre"))
        } else {
            // Trust state: no camera index. Say so calmly and point at the fix.
            let row = infoRow(symbol: "video.slash", tint: .secondaryLabel,
                              title: "Camera avoidance is off",
                              detail: "No camera data yet. Import a DeFlock GeoJSON export in Setup.")
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.openSetup?(false) })
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func fieldsCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .tertiarySystemFill
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous

        func dot(_ symbol: String, _ color: UIColor) -> UIImageView {
            let v = UIImageView(image: UIImage(systemName: symbol))
            v.tintColor = color
            v.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalToConstant: 20).isActive = true
            return v
        }
        let fromRow = UIStackView(arrangedSubviews: [dot("circle.circle", .secondaryLabel), fromField])
        fromRow.spacing = 8
        fromRow.alignment = .center
        let toRow = UIStackView(arrangedSubviews: [dot("mappin.circle.fill", Theme.danger), toField])
        toRow.spacing = 8
        toRow.alignment = .center
        let fields = UIStackView(arrangedSubviews: [fromRow, separator(), toRow])
        fields.axis = .vertical
        fields.spacing = 2

        let swap = Theme.roundButton(symbol: "arrow.up.arrow.down", label: "Swap start and destination") { [weak self] in
            guard let self else { return }
            (self.fromField.text, self.toField.text) = (self.toField.text, self.fromField.text)
            (self.origin, self.destination) = (self.destination, self.origin)
        }
        let row = UIStackView(arrangedSubviews: [fields, swap])
        row.spacing = 4
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
        ])
        return card
    }

    private func header(_ title: String) -> UIView {
        let label = Theme.label(title, .headline, .semibold)
        label.accessibilityTraits = .header
        let close = Theme.roundButton(symbol: "xmark.circle.fill", label: "Close") { [weak self] in
            self?.planTask?.cancel()
            self?.view.endEditing(true)
            self?.show(.explore)
        }
        close.tintColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [label, close])
        row.alignment = .center
        return row
    }

    private func planContent(status: String?, busy: Bool) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(header("Directions"))
        stack.addArrangedSubview(fieldsCard())

        if let status {
            let spinner = UIActivityIndicatorView(style: .medium)
            if busy { spinner.startAnimating() }
            let row = UIStackView(arrangedSubviews: [spinner, Theme.label(status, .footnote, color: .secondaryLabel)])
            row.spacing = 8
            row.alignment = .center
            stack.addArrangedSubview(row)
        } else {
            stack.addArrangedSubview(Theme.button("Find routes", symbol: "arrow.triangle.turn.up.right.diamond",
                                                  kind: .primary) { [weak self] in self?.findRoutes() })
            stack.addArrangedSubview(Theme.label(
                model.hasCameras
                    ? "Compares the fastest route with ones that pass fewer cameras."
                    : "Camera avoidance is off until camera data is imported in Setup.",
                .caption1, color: .secondaryLabel))
        }
        return stack
    }

    private func failedContent(_ message: String, offerDemo: Bool, offerSetup: Bool) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(header("Directions"))
        stack.addArrangedSubview(infoRow(symbol: "exclamationmark.triangle.fill", tint: Theme.danger,
                                         title: "Couldn't continue", detail: message))
        let buttons = UIStackView()
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        buttons.addArrangedSubview(Theme.button("Try again", symbol: "arrow.clockwise", kind: .primary) { [weak self] in
            self?.show(.plan)
        })
        if offerSetup {
            buttons.addArrangedSubview(Theme.button("Open Setup", symbol: "gearshape", kind: .tinted) { [weak self] in
                self?.openSetup?(false)
            })
        }
        stack.addArrangedSubview(buttons)
        if offerDemo {
            // An explicit choice, never a silent substitute for the route the user asked for.
            stack.addArrangedSubview(Theme.button("Drive the built-in demo route", symbol: "play.circle",
                                                  kind: .plain) { [weak self] in self?.driveDemo() })
            stack.addArrangedSubview(Theme.label("Routing needs the network. The demo route runs offline in Lower Manhattan.",
                                                 .caption1, color: .secondaryLabel))
        }
        return stack
    }

    private var selectedOption: ScoredRoute? {
        options.first { $0.kind == selected } ?? options.first
    }

    private func optionsContent() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.addArrangedSubview(header("Drive"))
        guard let option = selectedOption, let fastest = options.first else { return stack }

        if options.count > 1 {
            let tabs = UISegmentedControl(items: options.map { "\($0.kind.title) \(Format.duration($0.durationSeconds))" })
            tabs.selectedSegmentIndex = options.firstIndex { $0.kind == option.kind } ?? 0
            tabs.addAction(UIAction { [weak self, weak tabs] _ in
                guard let self, let tabs else { return }
                self.select(self.options[tabs.selectedSegmentIndex].kind)
            }, for: .valueChanged)
            tabs.setTitleTextAttributes([.font: Theme.digits(.caption1, .medium)], for: .normal)
            stack.addArrangedSubview(tabs)
        }

        let time = Theme.label(Format.duration(option.durationSeconds), .title1, .bold, color: Theme.time, lines: 1)
        time.font = Theme.digits(.title1, .bold)
        let arrival = Date().addingTimeInterval(option.durationSeconds)
        let delta = option.durationSeconds - fastest.durationSeconds
        var line = [Format.distance(option.distanceMeters),
                    "arrive \(arrival.formatted(date: .omitted, time: .shortened))"]
        if delta >= 60 { line.insert("+\(Format.duration(delta))", at: 0) }
        let meta = Theme.label(line.joined(separator: " · "), .footnote, color: .secondaryLabel)
        meta.font = Theme.digits(.footnote)
        let timeBlock = UIStackView(arrangedSubviews: [time, meta])
        timeBlock.axis = .vertical
        timeBlock.spacing = 2
        stack.addArrangedSubview(timeBlock)

        stack.addArrangedSubview(cameraSummary(for: option, fastest: fastest))

        let start = Theme.button("Start", symbol: "location.north.fill", kind: .primary) { [weak self] in
            self?.startDrive()
        }
        let preview = Theme.button("Preview", symbol: "eye", kind: .tinted) { [weak self] in
            self?.fitSelectedRoute()
            self?.sheet.move(to: .collapsed)
        }
        let details = Theme.button("Details", symbol: "list.bullet", kind: .plain) { [weak self] in
            self?.sheet.move(to: .expanded)
        }
        let buttons = UIStackView(arrangedSubviews: [start, preview, details])
        buttons.spacing = 8
        buttons.distribution = .fillProportionally
        stack.addArrangedSubview(buttons)

        stack.addArrangedSubview(detailsSection(for: option, fastest: fastest))
        return stack
    }

    /// "1 unavoidable camera · avoids 2 · 150 m buffer". Calm wording: an unavoidable camera is
    /// an honest outcome, not an error.
    private func cameraSummary(for option: ScoredRoute, fastest: ScoredRoute) -> UIView {
        guard model.hasCameras else {
            return infoRow(symbol: "video.slash", tint: .secondaryLabel, title: "Camera avoidance is off",
                           detail: "No camera data loaded. Import it in Setup.")
        }
        let avoided = Set(fastest.hits.map(\.camera.id)).subtracting(option.hits.map(\.camera.id)).count
        var parts = [option.cameraCount == 0 ? "No mapped cameras" : Format.count(option.cameraCount, "camera") + " on route"]
        if avoided > 0 { parts.append("avoids \(avoided)") }
        parts.append("\(Int(model.settings.avoidanceRadiusMeters)) m buffer")
        var detail: String? = nil
        if let same = option.sameAs { detail = "Same route as \(same.title)." }
        else if option.cameraCount > 0 && option.kind == .lowExposure { detail = "No detour found that avoids them." }
        return infoRow(symbol: option.cameraCount == 0 ? "checkmark.shield.fill" : "video.fill",
                       tint: option.cameraCount == 0 ? .systemGreen : Theme.camera,
                       title: parts.joined(separator: " · "), detail: detail)
    }

    private let detailsContainer = UIStackView()

    /// Route details, visible when the sheet is pulled up: exposure along the route (Google's
    /// traffic chart reused for cameras) and the camera list.
    private func detailsSection(for option: ScoredRoute, fastest: ScoredRoute) -> UIView {
        let stack = detailsContainer
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.axis = .vertical
        stack.spacing = 10
        stack.isHidden = sheet.detent != .expanded
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(sectionHeader("Exposure along the route"))
        let bar = ExposureBarView(axis: .horizontal)
        bar.configure(total: option.distanceMeters, hits: option.hits)
        stack.addArrangedSubview(bar)
        let ends = UIStackView(arrangedSubviews: [
            Theme.label("Start", .caption2, color: .secondaryLabel),
            UIView(),
            Theme.label(Format.distance(option.distanceMeters), .caption2, color: .secondaryLabel),
        ])
        stack.addArrangedSubview(ends)

        stack.addArrangedSubview(sectionHeader("Cameras"))
        if option.hits.isEmpty {
            stack.addArrangedSubview(infoRow(symbol: "checkmark.shield", tint: .systemGreen,
                                             title: "No mapped cameras on this route", detail: nil))
        }
        for hit in option.hits {
            let row = infoRow(symbol: "video.fill", tint: Theme.camera,
                              title: "Unavoidable · at \(Format.distance(hit.along))",
                              detail: "Passes \(Format.distance(hit.distance))" +
                                (hit.camera.facingText.map { " · faces \($0)" } ?? ""))
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.inspect(hit.camera) })
            stack.addArrangedSubview(row)
        }
        let onRoute = Set(option.hits.map(\.camera.id))
        for hit in fastest.hits where !onRoute.contains(hit.camera.id) {
            let row = infoRow(symbol: "video.slash", tint: .secondaryLabel,
                              title: "Avoided by detour",
                              detail: "Would pass \(Format.distance(hit.distance)) on the Fastest route")
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.inspect(hit.camera) })
            stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(Theme.label(
            "Camera data is crowdsourced and incomplete. A route with no cameras shown may still pass unmapped ones.",
            .caption2, color: .secondaryLabel))
        stack.addArrangedSubview(Theme.label(
            "Turn-by-turn steps aren't available yet: the routing service's step data isn't read.",
            .caption2, color: .tertiaryLabel))
        return stack
    }

    private func showDetailsIfNeeded() {
        guard detailsContainer.isHidden else { return }
        Theme.animate({ self.detailsContainer.isHidden = false })
    }

    // MARK: - Actions

    private func select(_ kind: RouteOptionKind) {
        selected = kind
        drawRoutes(animated: false)
        let keep = sheet.detent
        sheet.setContent(optionsContent(), detent: keep)
    }

    private func directions(to coordinate: Coordinate, label: String) {
        destination = coordinate
        toField.text = label
        show(.plan)
        findRoutes()
    }

    @objc private func mapLongPressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else { return }
        let point = press.location(in: map)
        let coordinate = map.convert(point, toCoordinateFrom: map).ghosted
        if let droppedPin { map.removeAnnotation(droppedPin) }
        let pin = MKPointAnnotation()
        pin.coordinate = coordinate.cl
        pin.title = "Dropped pin"
        map.addAnnotation(pin)
        droppedPin = pin

        let sheetController = UIAlertController(title: "Dropped pin", message: Format.coordinate(coordinate),
                                                preferredStyle: .actionSheet)
        sheetController.addAction(UIAlertAction(title: "Directions to here", style: .default) { [weak self] _ in
            self?.directions(to: coordinate, label: Format.coordinate(coordinate))
        })
        sheetController.addAction(UIAlertAction(title: "Start from here", style: .default) { [weak self] _ in
            guard let self else { return }
            self.origin = coordinate
            self.fromField.text = Format.coordinate(coordinate)
            self.show(.plan)
        })
        for name in ["Home", "Work"] {
            sheetController.addAction(UIAlertAction(title: "Save as \(name)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.model.savePlace(named: name, at: coordinate)
                self.rebuildChips()
                if case .explore = self.stage { self.show(.explore) }
            })
        }
        sheetController.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            guard let self, let pin = self.droppedPin else { return }
            self.map.removeAnnotation(pin)
            self.droppedPin = nil
        })
        sheetController.popoverPresentationController?.sourceView = map
        sheetController.popoverPresentationController?.sourceRect = CGRect(origin: point, size: .zero)
        present(sheetController, animated: true)
    }

    @objc private func privacyTapped() { openSetup?(true) }

    private func recenter() {
        if let option = selectedOption, case .options = stage {
            fitSelectedRoute(option)
        } else {
            map.setRegion(MKCoordinateRegion(center: (origin ?? model.lastOrigin).cl,
                                             latitudinalMeters: 3000, longitudinalMeters: 3000), animated: true)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === fromField {
            toField.becomeFirstResponder()
        } else {
            findRoutes()
        }
        return true
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        if case .explore = stage { show(.plan) }
        if textField === fromField { origin = nil } else { destination = nil }
        sheet.move(to: .expanded)
    }

    /// Resolve both fields (coordinates, or a place name through Apple's search), then plan.
    private func findRoutes() {
        view.endEditing(true)
        planTask?.cancel()
        show(.loading("Finding the place…"))
        planTask = Task { [weak self] in
            guard let self else { return }
            do {
                var from = self.origin
                if from == nil { from = try await self.resolve(self.fromField.text, label: "From") }
                var to = self.destination
                if to == nil { to = try await self.resolve(self.toField.text, label: "To") }
                guard let from, let to else { return }
                guard !Task.isCancelled else { return }
                self.origin = from
                self.destination = to
                self.model.lastOrigin = from
                self.show(.loading("Comparing routes…"))
                let options = try await self.model.session.compare(from: from, to: to)
                guard !Task.isCancelled else { return }
                self.options = options
                // Default to the most private option, as the design does.
                self.selected = options.last?.kind ?? .fastest
                self.drawRoutes(animated: true)
                self.fitSelectedRoute()
                self.show(.options)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.show(.failed(message: Self.describe(error), offerDemo: error is RouterError || error is URLError,
                                  offerSetup: false))
            }
        }
    }

    private enum LookupError: LocalizedError {
        case empty(String)
        case notFound(String)
        var errorDescription: String? {
            switch self {
            case .empty(let label): return "\(label) is empty."
            case .notFound(let query): return "No place found for “\(query)”."
            }
        }
    }

    private func resolve(_ text: String?, label: String) async throws -> Coordinate {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LookupError.empty(label) }
        if let coordinate = CoordinateInput.parseIfValid(trimmed) { return coordinate }
        if let place = model.places.items.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return place.coordinate
        }
        // Place names go to Apple's search service; coordinates and saved places never leave
        // the device for this step. Setup's privacy section says so.
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = map.region
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw LookupError.notFound(trimmed) }
        return item.placemark.coordinate.ghosted
    }

    private func startDrive() {
        guard let option = selectedOption else { return }
        Task { [weak self] in
            guard let self else { return }
            let session = self.model.session
            if session.phase != .ready {
                self.show(.loading("Connecting to this iPhone's location service…"))
                await session.start()
            }
            guard session.canDrive else {
                let reason: String
                if case .failed(let why) = session.phase { reason = why } else { reason = session.phase.message }
                self.show(.failed(message: reason, offerDemo: false, offerSetup: true))
                return
            }
            session.drive(option: option)
            self.presentDrive(option)
        }
    }

    private func driveDemo() {
        let path = RoutePath(AppModel.demoRoute)
        let candidate = RouteCandidate(polyline: AppModel.demoRoute, distanceMeters: path.length,
                                       durationSeconds: path.length / 13.4)
        let analyzer = model.hasCameras
            ? ExposureAnalyzer(index: model.cameras, radius: model.settings.avoidanceRadiusMeters)
            : nil
        guard let demo = RouteComparison.options(alternatives: [candidate], avoided: nil,
                                                 analyzer: analyzer, anchors: []).first else { return }
        options = [demo]
        selected = demo.kind
        drawRoutes(animated: true)
        startDrive()
    }

    private func presentDrive(_ option: ScoredRoute) {
        let drive = DriveViewController(model: model, option: option)
        drive.onFinish = { [weak self] restored in
            guard let self else { return }
            self.show(.options)
            if restored { Toast.show("Real location restored", in: self.view) }
        }
        drive.modalPresentationStyle = .fullScreen
        drive.modalTransitionStyle = .crossDissolve
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        present(drive, animated: true)
    }

    private func inspect(_ camera: CameraNode) {
        let status: CameraInspectorViewController.RouteStatus
        if let option = selectedOption, case .options = stage {
            if let hit = option.hits.first(where: { $0.camera.id == camera.id }) {
                status = .onRoute(passes: hit.distance, kind: option.kind)
            } else if options.contains(where: { o in o.hits.contains { $0.camera.id == camera.id } }) {
                status = .avoided(kind: option.kind)
            } else {
                status = .notOnRoute
            }
        } else {
            status = .noRoute
        }
        let inspector = CameraInspectorViewController(camera: camera, status: status)
        if let sheetController = inspector.sheetPresentationController {
            sheetController.detents = [.medium(), .large()]
            sheetController.prefersGrabberVisible = true
        }
        present(inspector, animated: true)
    }

    // MARK: - Map content

    private func clearRoutes() {
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations.filter { $0 is RouteBubbleAnnotation })
        options = []
    }

    private func drawRoutes(animated: Bool) {
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations.filter { $0 is RouteBubbleAnnotation })
        guard !options.isEmpty else { return }
        // Distinct routes only; the selected one is drawn last so it sits on top.
        let twin = selectedOption?.sameAs
        let distinct = options.filter { $0.kind == selected || ($0.sameAs == nil && $0.kind != twin) }
        let ordered = distinct.filter { $0.kind != selected } + distinct.filter { $0.kind == selected }
        for option in ordered {
            map.addOverlay(MapStyle.line(option.candidate.polyline, tag: option.kind.rawValue), level: .aboveRoads)
            let mid = option.candidate.polyline[option.candidate.polyline.count / 2]
            let text = "\(Format.duration(option.durationSeconds)) · \(option.cameraCount) cam"
            map.addAnnotation(RouteBubbleAnnotation(kind: option.kind, coordinate: mid.cl,
                                                    text: text, cameraCount: option.cameraCount))
        }
        if showBuffers, let option = selectedOption {
            for hit in option.hits {
                map.addOverlay(MKCircle(center: hit.camera.coordinate.cl, radius: model.settings.avoidanceRadiusMeters),
                               level: .aboveRoads)
            }
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            // A short reveal in place of a stroke-end animation, which MKPolylineRenderer lacks.
            map.alpha = 0.6
            UIView.animate(withDuration: 0.6) { self.map.alpha = 1 }
        }
    }

    private func fitSelectedRoute(_ option: ScoredRoute? = nil) {
        guard let route = option ?? selectedOption,
              let region = MapStyle.region(fitting: route.candidate.polyline) else { return }
        map.setRegion(region, animated: true)
    }

    private func refreshCameraPins() {
        let existing = map.annotations.compactMap { $0 as? CameraAnnotation }
        guard showCameras, model.hasCameras, map.region.span.latitudeDelta < 0.25 else {
            map.removeAnnotations(existing)
            return
        }
        let wanted = MapStyle.cameras(in: map.region, from: model.cameras)
        let wantedIDs = Set(wanted.map(\.id))
        let have = Set(existing.map(\.camera.id))
        map.removeAnnotations(existing.filter { !wantedIDs.contains($0.camera.id) })
        map.addAnnotations(wanted.filter { !have.contains($0.id) }.map(CameraAnnotation.init))
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        MapStyle.renderer(for: overlay, selectedTag: selected.rawValue)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        MapStyle.view(for: annotation, on: mapView, selectedKind: selected)
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        refreshCameraPins()
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
        if let camera = annotation as? CameraAnnotation {
            mapView.deselectAnnotation(camera, animated: false)
            inspect(camera.camera)
        } else if let bubble = annotation as? RouteBubbleAnnotation {
            mapView.deselectAnnotation(bubble, animated: false)
            select(bubble.kind)
        } else if let cluster = annotation as? MKClusterAnnotation {
            mapView.deselectAnnotation(cluster, animated: false)
            mapView.showAnnotations(cluster.memberAnnotations, animated: true)
        }
    }

    static func describe(_ error: Error) -> String {
        if let router = error as? RouterError { return router.description }
        if let url = error as? URLError, url.code == .notConnectedToInternet {
            return "You're offline. Routing needs the network."
        }
        return (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }
}

/// A tap recognizer that runs a closure, so rows can act like buttons without a subclass each.
final class ClosureTap: UITapGestureRecognizer {
    private let handler: @MainActor () -> Void

    init(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(fire))
    }

    @objc private func fire() { handler() }
}
#endif
