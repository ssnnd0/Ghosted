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

    private let map = MKMapView()
    private let sheet = BottomSheetView(frame: .zero)
    private let topBar = Theme.panel(cornerRadius: 24)
    private var joystick: JoystickOverlay?
    private var scheduleTask: Task<Void, Never>?
    private let rail = Theme.panel(cornerRadius: 22)
    private let railStack = UIStackView()
    private let privacyPill = Theme.panel(cornerRadius: 15)

    // Route fields live for the whole flow so their text survives stage changes.
    private let fromField = UITextField()
    private let toField = UITextField()
    private let suggester = PlaceSuggester()
    private let suggestionsView = SuggestionsView(frame: .zero)
    /// The field the suggestions are for.
    private weak var suggestingFor: UITextField?
    private var suggestionTask: Task<Void, Never>?

    private var stage: Stage = .explore
    private var options: [ScoredRoute] = []
    private var selected: RouteOptionKind = .lowExposure
    private var origin: Coordinate?
    private let nearbyProvider = NearbyPlacesProvider()
    private var nearbyCategory: PlaceCategory = .food
    /// True once the map has jumped to the phone's real position at launch.
    private var centredOnUser = false
    private var destination: Coordinate?
    private var showCameras = true
    private var showBuffers = true
    private var droppedPin: MKPointAnnotation?
    private var mode: LocationMode
    /// The map's two position markers, kept so they move instead of being rebuilt every second.
    private let realMarker = RealLocationAnnotation()
    private var realMarkerOnMap = false
    private var realMarkerWasLive = true
    private var exploreKey = ""
    private var simMarker: MKPointAnnotation?
    private var planTask: Task<Void, Never>?
    private var driveTask: Task<Void, Never>?
    /// The model's planning generation the current options were computed with.
    private var optionsGeneration = -1

    init(model: AppModel) {
        self.model = model
        self.mode = model.mode
        super.init(nibName: nil, bundle: nil)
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

        refreshLocationMarkers()
        refreshPins()
        model.observeLocation(self) { [weak self] in
            guard let self else { return }
            self.refreshLocationMarkers()
            // First real fix of this launch: jump straight to it.
            if !self.centredOnUser, let here = LocationPresentation.freshCoordinate(self.model.real.fix) {
                self.centredOnUser = true
                self.map.setRegion(MKCoordinateRegion(center: here.cl, latitudinalMeters: 1500,
                                                      longitudinalMeters: 1500), animated: true)
            }
            // Rebuild the sheet only when what it says changed, not on every GPS fix.
            let key = self.model.presentation.title + self.model.presentation.detail() + "\(self.model.real.access)"
            if key != self.exploreKey, case .explore = self.stage, self.presentedViewController == nil {
                self.show(.explore)
            }
        }
        model.observePlaces(self) { [weak self] in
            guard let self else { return }
            self.refreshPins()
            if case .explore = self.stage { self.show(.explore) }
        }
        model.observePhase(self) { [weak self] phase in
            guard let self, case .failed(let why) = phase, self.model.session.simulatedPosition != nil else { return }
            Toast.show(why, symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: self.view)
        }
        model.observeMapStyle(self) { [weak self] in self?.applyMapStyle() }
        model.observeCameras(self) { [weak self] in
            guard let self else { return }
            self.refreshCameraPins()
            if case .explore = self.stage { self.show(.explore) }
        }
        // New cameras or a new buffer make shown options stale: plan again.
        model.observePlanning(self) { [weak self] in
            guard let self else { return }
            switch self.stage {
            case .options, .loading:
                // A drive that is still connecting would otherwise start the stale route,
                // and old bubbles would reopen stale summaries.
                self.driveTask?.cancel()
                self.clearRoutes()
                self.optionsGeneration = -1
                // Re-plan underneath Settings too, so options are current when it closes;
                // only a running drive keeps its route.
                if !(self.presentedViewController is DriveViewController) { self.findRoutes() }
            default:
                break
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Asks for location permission the first time, then follows the real position.
        model.real.start()
        startScheduleWatcher()
    }

    /// Any change to an endpoint invalidates computed options.
    private func endpointsChanged() {
        planTask?.cancel()
        driveTask?.cancel()
        options = []
        optionsGeneration = -1
        drawRoutes(animated: false)
        switch stage {
        case .options, .loading, .failed: show(.plan)
        default: break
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
        applyMapStyle()
        view.addSubview(map)
        NSLayoutConstraint.activate([
            map.topAnchor.constraint(equalTo: view.topAnchor),
            map.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            map.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // Open on the phone's real position, not a default city: the last real fix is stored, so
        // there is one even before this launch's first GPS fix arrives.
        let start = model.real.fix?.coordinate ?? model.currentOrigin
        centredOnUser = LocationPresentation.freshCoordinate(model.real.fix) != nil
        map.setRegion(MKCoordinateRegion(center: start.cl, latitudinalMeters: 1500, longitudinalMeters: 1500),
                      animated: false)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(mapLongPressed(_:)))
        map.addGestureRecognizer(press)
    }

    /// Top: settings gear and search in one floating bar. Right: a vertical tool rail, map
    /// tools within thumb reach of the right hand. Bottom left: the privacy pill.
    private func buildFloatingControls() {
        let gear = Theme.roundButton(symbol: "gearshape.fill", label: "Settings") { [weak self] in
            self?.presentSettings(privacy: false)
        }
        gear.tintColor = Theme.route
        var config = UIButton.Configuration.plain()
        config.title = "Search places or lat, lon"
        config.image = UIImage(systemName: "magnifyingglass")
        config.imagePadding = 8
        config.baseForegroundColor = .secondaryLabel
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        let search = PressableButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.show(.plan)
            self.toField.becomeFirstResponder()
        })
        search.contentHorizontalAlignment = .leading
        search.accessibilityLabel = "Search for a destination"
        let bar = UIStackView(arrangedSubviews: [gear, search])
        bar.spacing = 0
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false
        topBar.contentView.addSubview(bar)
        view.addSubview(topBar)

        railStack.axis = .vertical
        railStack.translatesAutoresizingMaskIntoConstraints = false
        rail.contentView.addSubview(railStack)
        view.addSubview(rail)
        refreshRail()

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
        privacyPill.accessibilityLabel = "No account. Opens Privacy and data in Settings."
        privacyPill.accessibilityTraits = .button
        privacyPill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(privacyTapped)))
        view.addSubview(privacyPill)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topBar.contentView.topAnchor, constant: 2),
            bar.bottomAnchor.constraint(equalTo: topBar.contentView.bottomAnchor, constant: -2),
            bar.leadingAnchor.constraint(equalTo: topBar.contentView.leadingAnchor, constant: 2),
            bar.trailingAnchor.constraint(equalTo: topBar.contentView.trailingAnchor, constant: -8),
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            topBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            railStack.topAnchor.constraint(equalTo: rail.contentView.topAnchor),
            railStack.bottomAnchor.constraint(equalTo: rail.contentView.bottomAnchor),
            railStack.leadingAnchor.constraint(equalTo: rail.contentView.leadingAnchor),
            railStack.trailingAnchor.constraint(equalTo: rail.contentView.trailingAnchor),
            rail.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 16),
            rail.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            pillRow.topAnchor.constraint(equalTo: privacyPill.contentView.topAnchor, constant: 6),
            pillRow.bottomAnchor.constraint(equalTo: privacyPill.contentView.bottomAnchor, constant: -6),
            pillRow.leadingAnchor.constraint(equalTo: privacyPill.contentView.leadingAnchor, constant: 10),
            pillRow.trailingAnchor.constraint(equalTo: privacyPill.contentView.trailingAnchor, constant: -10),
            privacyPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
        ])
    }

    /// The tool rail: recenter, directions, satellite, cameras, buffers. Toggles show their
    /// state with a filled symbol and a VoiceOver value, not colour alone.
    private func refreshRail() {
        func tool(_ symbol: String, _ label: String, on: Bool? = nil,
                  _ action: @escaping @MainActor () -> Void) -> UIButton {
            let b = Theme.roundButton(symbol: symbol, label: label, action: action)
            if let on {
                b.tintColor = on ? Theme.route : .secondaryLabel
                b.accessibilityValue = on ? "On" : "Off"
            } else {
                b.tintColor = Theme.route
            }
            return b
        }
        let tools: [UIButton] = [
            tool("location.fill", "Recenter") { [weak self] in self?.recenter() },
            tool("gamecontroller.fill", "Joystick", on: joystick != nil) { [weak self] in
                self?.toggleJoystick()
            },
            tool("bookmark.fill", "Saved pins and paths") { [weak self] in self?.presentSaved() },
            tool("arrow.triangle.turn.up.right.diamond.fill", "Directions") { [weak self] in
                guard let self else { return }
                self.show(.plan)
                self.toField.becomeFirstResponder()
            },
            {
                let b = tool(model.mapLook.symbol, "Map style and places") {}
                b.menu = mapStyleMenu()
                b.showsMenuAsPrimaryAction = true
                b.accessibilityValue = "\(model.mapLook.title), \(model.placeFilter.title)"
                return b
            }(),
            tool(showCameras ? "video.fill" : "video.slash", "Camera pins", on: showCameras) { [weak self] in
                guard let self else { return }
                self.showCameras.toggle()
                self.refreshCameraPins()
                self.refreshRail()
            },
            tool(showBuffers ? "circle.dashed.inset.filled" : "circle.dashed", "Camera buffers",
                 on: showBuffers) { [weak self] in
                guard let self else { return }
                self.showBuffers.toggle()
                self.drawRoutes(animated: false)
                self.refreshRail()
            },
        ]
        Theme.crossfade(rail, duration: 0.15) {
            self.railStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (i, t) in tools.enumerated() {
                if i > 0 { self.railStack.addArrangedSubview(separator()) }
                self.railStack.addArrangedSubview(t)
            }
        }
    }

    /// Settings as a sheet over the map, the way Vanish and Apple Maps both do it, so the
    /// map stays the whole screen.
    func presentSettings(privacy: Bool) {
        let settings = SetupViewController(model: model)
        let nav = UINavigationController(rootViewController: settings)
        if let sheet = nav.sheetPresentationController {
            // Half height first, like iOS Settings from a widget; Privacy opens full height.
            sheet.detents = privacy ? [.large()] : [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
        present(nav, animated: true) {
            if privacy { settings.scrollToPrivacy() }
        }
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
            self.rail.isUserInteractionEnabled = !hidden
            self.privacyPill.isUserInteractionEnabled = !hidden
            Theme.animate({
                self.privacyPill.alpha = hidden ? 0 : 1
                self.rail.alpha = hidden ? 0 : 1
                let shift = CGAffineTransform(translationX: hidden ? 24 : 0, y: 0)
                self.rail.transform = UIAccessibility.isReduceMotionEnabled ? .identity : shift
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
        fromField.text = Self.currentLocationText
        fromField.accessibilityLabel = "From"
        toField.accessibilityLabel = "To"
        for field in [fromField, toField] {
            field.addAction(UIAction { [weak self, weak field] _ in
                guard let self, let field else { return }
                self.updateSuggestions(for: field)
            }, for: .editingChanged)
        }
        suggestionsView.isHidden = true
        suggestionsView.onChoose = { [weak self] suggestion in self?.choose(suggestion) }
        suggester.onUpdate = { [weak self] rows in
            guard let self, self.suggestingFor != nil else { return }
            self.suggestionsView.show(rows)
        }
    }

    // MARK: - Suggestions

    private func updateSuggestions(for field: UITextField) {
        suggestingFor = field
        // Picking "Current location" only makes sense as a start.
        suggester.update(field.text ?? "", near: map.region, places: model.places.items,
                         offerCurrent: field === fromField)
    }

    private func hideSuggestions() {
        suggestingFor = nil
        suggester.clear()
        suggestionsView.show([])
    }

    private func choose(_ suggestion: PlaceSuggestion) {
        guard let field = suggestingFor else { return }
        let isFrom = field === fromField
        field.text = suggestion.title
        hideSuggestions()
        suggestionTask?.cancel()
        suggestionTask = Task { [weak self] in
            guard let self else { return }
            let coordinate = try? await self.suggester.resolve(suggestion, current: self.model.currentOrigin)
            guard !Task.isCancelled, field.text == suggestion.title else { return }
            if isFrom { self.origin = coordinate } else { self.destination = coordinate }
            // A place that can't be looked up stays as text; Find routes searches for it again.
            if isFrom, self.mode != .teleport {
                self.toField.becomeFirstResponder()
            } else if !(self.toField.text ?? "").isEmpty {
                self.findRoutes()
            }
        }
    }

    /// What the From field says when it means "wherever the phone is now".
    private static let currentLocationText = "Current location"

    private static func isCurrentLocationText(_ text: String?) -> Bool {
        ["current location", "my location", "simulated location"]
            .contains((text ?? "").trimmingCharacters(in: .whitespaces).lowercased())
    }

    private func applyMapStyle() {
        MapStyle.configure(map, look: model.mapLook, places: model.placeFilter, traffic: model.showsTraffic)
    }

    /// Map look and which places to pin, in one menu on the rail.
    private func mapStyleMenu() -> UIMenu {
        let looks = MapLook.allCases.map { look in
            UIAction(title: look.title, image: UIImage(systemName: look.symbol),
                     state: model.mapLook == look ? .on : .off) { [weak self] _ in
                self?.model.mapLook = look
                self?.refreshRail()
            }
        }
        let places = PlaceFilter.allCases.map { filter in
            UIAction(title: filter.title, image: UIImage(systemName: filter.symbol),
                     state: model.placeFilter == filter ? .on : .off) { [weak self] _ in
                self?.model.placeFilter = filter
                self?.refreshRail()
            }
        }
        let globe = UIAction(title: "Show the globe", image: UIImage(systemName: "globe.americas.fill")) { [weak self] _ in
            self?.showGlobe()
        }
        return UIMenu(title: "", children: [
            UIMenu(title: "", options: .displayInline, children: [globe]),
            UIMenu(title: "Map style", options: .displayInline, children: looks),
            UIMenu(title: "Places on the map", options: .displayInline, children: places),
        ])
    }

    /// Pulls the camera back until MapKit draws the 3D globe. Every look uses realistic elevation
    /// (see `MapStyle.configure`), which is what lets the map turn into a globe when zoomed out;
    /// pinching all the way out gets there too, this is the one-tap way.
    private func showGlobe() {
        let centre = map.region.center
        let from = CLLocationCoordinate2D(latitude: min(60, max(-60, centre.latitude)), longitude: centre.longitude)
        map.setCamera(MKMapCamera(lookingAtCenter: from, fromDistance: 4.0e7, pitch: 0, heading: 0),
                      animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Stages

    private func show(_ next: Stage) {
        stage = next
        let content: UIView
        var detent: BottomSheetView.Detent
        switch next {
        case .explore:
            content = exploreContent()
            exploreKey = model.presentation.title + model.presentation.detail() + "\(model.real.access)"
            detent = .collapsed
            sheet.collapsedHeight = model.presentation.isSimulating ? 300 : 260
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

        // Real and simulated position, always both visible when both exist.
        let presentation = model.presentation
        let simulating = presentation.isSimulating
        let access = model.real.access
        var detail = presentation.detail()
        if access == .denied {
            detail = "Location is off for Ghosted. Turn it on in iOS Settings → Privacy → Location Services."
        } else if access == .approximate || presentation.realIsCoarse && !simulating {
            detail = "Only an approximate position. Turn on Precise Location for Ghosted in iOS Settings."
        }
        stack.addArrangedSubview(infoRow(symbol: simulating ? "scope" : "location.fill",
                                         tint: simulating ? Theme.simulated : Theme.route,
                                         title: presentation.title, detail: detail))
        if simulating {
            stack.addArrangedSubview(Theme.button("Restore real location", symbol: "location.slash",
                                                  kind: .destructive) { [weak self] in self?.restoreReal() })
        }

        // One tap into each way of moving.
        stack.addArrangedSubview(ModeTiles.make(selected: nil) { [weak self] m in
            guard let self else { return }
            self.setMode(m)
            self.show(.plan)
            self.toField.becomeFirstResponder()
        })

        // Suggested places, like the chips under Google Maps' search bar.
        stack.addArrangedSubview(NearbyPlacesView(
            provider: nearbyProvider, selected: nearbyCategory,
            centre: { [weak self] in
                guard let self else { return Coordinate(latitude: 0, longitude: 0) }
                return self.model.guidanceFix ?? self.map.region.center.ghosted
            },
            onSelect: { [weak self] in self?.nearbyCategory = $0 },
            onDirections: { [weak self] place in self?.directions(to: place.coordinate, label: place.name) },
            onTeleport: { [weak self] place in self?.go(.teleport, to: place.coordinate, label: place.name) }))

        if !model.recents.items.isEmpty {
            stack.addArrangedSubview(sectionHeader("Recent"))
            for recent in model.recents.items.prefix(3) {
                let row = infoRow(symbol: "clock.arrow.circlepath", tint: .secondaryLabel,
                                  title: recent.name, detail: "Tap for directions")
                row.accessibilityTraits = .button
                row.addGestureRecognizer(ClosureTap { [weak self] in
                    self?.directions(to: recent.coordinate, label: recent.name)
                })
                stack.addArrangedSubview(row)
            }
        }
        let nearby = model.places.nearest(to: map.region.center.ghosted, limit: 3)
        stack.addArrangedSubview(sectionHeader(nearby.isEmpty ? "Tip" : "Saved nearby"))
        if nearby.isEmpty {
            stack.addArrangedSubview(infoRow(symbol: "hand.tap", tint: .secondaryLabel,
                                             title: "Touch and hold the map",
                                             detail: "Drop a pin to teleport, walk, fly or save it."))
        }
        for place in nearby {
            let row = infoRow(symbol: place.resolvedKind.symbol, tint: MapStyle.pinColor(place.resolvedKind),
                              title: place.name, detail: Format.coordinate(place.coordinate))
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.presentPinMenu(place) })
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
                detail: near.map { "Nearest to the map centre: \(Format.local($0))" }
                    ?? "None within 3 km of the map centre"))
        } else {
            // Trust state: no camera index. Say so calmly and point at the fix.
            let row = infoRow(symbol: "video.slash", tint: .secondaryLabel,
                              title: "Camera avoidance is off",
                              detail: "No camera data yet. Import a DeFlock GeoJSON export in Settings.")
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.presentSettings(privacy: false) })
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func fieldsCard(showFrom: Bool = true) -> UIView {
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
        let fields = UIStackView(arrangedSubviews: showFrom ? [fromRow, separator(), toRow] : [toRow])
        fields.axis = .vertical
        fields.spacing = 2

        let swap = Theme.roundButton(symbol: "arrow.up.arrow.down", label: "Swap start and destination") { [weak self] in
            guard let self else { return }
            (self.fromField.text, self.toField.text) = (self.toField.text, self.fromField.text)
            (self.origin, self.destination) = (self.destination, self.origin)
            self.endpointsChanged()
        }
        let row = UIStackView(arrangedSubviews: showFrom ? [fields, swap] : [fields])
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

    private func header(_ title: String, trailing: [UIView] = []) -> UIView {
        let label = Theme.label(title, .headline, .semibold)
        label.accessibilityTraits = .header
        let close = Theme.roundButton(symbol: "xmark.circle.fill", label: "Close") { [weak self] in
            self?.planTask?.cancel()
            self?.driveTask?.cancel()
            self?.view.endEditing(true)
            self?.show(.explore)
        }
        close.tintColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [label] + trailing + [close])
        row.alignment = .center
        return row
    }

    /// The four ways of moving, as one segmented control at the top of the planning sheet.
    private func modePicker() -> UIView {
        ModeTiles.make(selected: mode) { [weak self] next in
            guard let self, next != self.mode else { return }
            self.setMode(next)
            self.endpointsChanged()
            self.show(.plan)
        }
    }

    private func setMode(_ next: LocationMode) {
        mode = next
        model.mode = next
        // A pace chosen for one mode may not exist in another.
        if !next.multiplierChoices.contains(model.settings.speedMultiplier) {
            model.update { $0.speedMultiplier = 1 }
        }
    }

    private func planContent(status: String?, busy: Bool) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(header(mode == .teleport ? "Teleport" : "Directions"))
        stack.addArrangedSubview(modePicker())
        stack.addArrangedSubview(fieldsCard(showFrom: mode != .teleport))
        stack.addArrangedSubview(suggestionsView)

        if let status {
            let spinner = UIActivityIndicatorView(style: .medium)
            if busy { spinner.startAnimating() }
            let row = UIStackView(arrangedSubviews: [spinner, Theme.label(status, .footnote, color: .secondaryLabel)])
            row.spacing = 8
            row.alignment = .center
            stack.addArrangedSubview(row)
        } else {
            let (title, symbol): (String, String) = {
                switch mode {
                case .teleport: return ("Teleport", "scope")
                case .fly: return ("Preview flight", "airplane")
                case .walk: return ("Find walking route", "figure.walk")
                case .drive: return ("Find routes", "arrow.triangle.turn.up.right.diamond")
                @unknown default: return ("Go", "location.fill")
                }
            }()
            stack.addArrangedSubview(Theme.button(title, symbol: symbol, kind: .primary) { [weak self] in
                self?.findRoutes()
            })
            let hint: String
            switch mode {
            case .teleport: hint = "Jumps there and stays put until you restore your real location."
            case .fly: hint = "A straight line at 360 km/h, ignoring roads. Use the speed picker to go faster."
            case .walk: hint = "Follows the road network at walking pace. Footpaths aren't used, so it can differ from a real walk."
            case .drive:
                hint = model.hasCameras
                    ? "Compares the fastest route with ones that pass fewer cameras."
                    : "Camera avoidance is off until camera data is imported in Settings."
            @unknown default: hint = ""
            }
            stack.addArrangedSubview(Theme.label(hint, .caption1, color: .secondaryLabel))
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
            buttons.addArrangedSubview(Theme.button("Open Settings", symbol: "gearshape", kind: .tinted) { [weak self] in
                self?.presentSettings(privacy: false)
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
        let save = Theme.roundButton(symbol: "bookmark", label: "Save as favourite path") { [weak self] in
            self?.promptSavePath()
        }
        save.tintColor = Theme.route
        stack.addArrangedSubview(header(mode.title, trailing: [save]))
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
        var line = [Format.local(option.distanceMeters),
                    "arrive \(arrival.formatted(date: .omitted, time: .shortened))"]
        if delta >= 60 { line.insert("+\(Format.duration(delta))", at: 0) }
        if option.candidate.traffic.isKnown { line.append(option.candidate.traffic.title.lowercased()) }
        let meta = Theme.label(line.joined(separator: " · "), .footnote, color: .secondaryLabel)
        meta.font = Theme.digits(.footnote)
        let timeBlock = UIStackView(arrangedSubviews: [time, meta])
        timeBlock.axis = .vertical
        timeBlock.spacing = 2
        stack.addArrangedSubview(timeBlock)

        if mode == .drive { stack.addArrangedSubview(cameraSummary(for: option, fastest: fastest)) }
        stack.addArrangedSubview(speedPicker())

        let start = Theme.button(mode == .fly ? "Fly" : "Start", symbol: mode == .fly ? "airplane" : "location.north.fill",
                                 kind: .primary) { [weak self] in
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

        // Ordinary directions: guidance from the real GPS, nothing simulated.
        // Driving only: walking options come from a car-profile router, so their turns would
        // send a pedestrian along roads meant for cars.
        if mode == .drive {
            let navigate = Theme.button("Navigate with real GPS", symbol: "arrow.triangle.turn.up.right.diamond.fill",
                                        kind: .tinted) { [weak self] in
                self?.startNavigation()
            }
            stack.addArrangedSubview(navigate)
        }

        stack.addArrangedSubview(detailsSection(for: option, fastest: fastest))
        return stack
    }

    /// Simulation speed, chosen before Start like a pace. Drive mode can still change it.
    private func speedPicker() -> UIView {
        let choices = mode.multiplierChoices
        let picker = UISegmentedControl(items: choices.map { $0 == 1 ? "Real time" : Format.multiplier($0) })
        picker.selectedSegmentIndex = choices.firstIndex(of: model.settings.speedMultiplier) ?? 0
        picker.setTitleTextAttributes([.font: Theme.digits(.caption1, .medium)], for: .normal)
        picker.accessibilityLabel = "Simulation speed"
        picker.addAction(UIAction { [weak self, weak picker] _ in
            guard let picker, picker.selectedSegmentIndex >= 0 else { return }
            self?.model.update { $0.speedMultiplier = choices[picker.selectedSegmentIndex] }
        }, for: .valueChanged)
        let label = Theme.label("Speed", .caption1, .medium, color: .secondaryLabel, lines: 1)
        let row = UIStackView(arrangedSubviews: [label, picker])
        row.spacing = 10
        row.alignment = .center
        return row
    }

    /// "1 unavoidable camera · avoids 2 · 150 m buffer". Calm wording: an unavoidable camera is
    /// an honest outcome, not an error.
    private func cameraSummary(for option: ScoredRoute, fastest: ScoredRoute) -> UIView {
        guard model.hasCameras else {
            return infoRow(symbol: "video.slash", tint: .secondaryLabel, title: "Camera avoidance is off",
                           detail: "No camera data loaded. Import it in Settings.")
        }
        let avoided = Set(fastest.hits.map(\.camera.id)).subtracting(option.hits.map(\.camera.id)).count
        var parts = [option.cameraCount == 0 ? "No mapped cameras" : Format.count(option.cameraCount, "camera") + " on route"]
        if avoided > 0 { parts.append("avoids \(avoided)") }
        parts.append("\(Format.localPrecise(model.settings.avoidanceRadiusMeters)) buffer")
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
            Theme.label(Format.local(option.distanceMeters), .caption2, color: .secondaryLabel),
        ])
        stack.addArrangedSubview(ends)

        stack.addArrangedSubview(sectionHeader("Cameras"))
        if option.hits.isEmpty {
            stack.addArrangedSubview(infoRow(symbol: "checkmark.shield", tint: .systemGreen,
                                             title: "No mapped cameras on this route", detail: nil))
        }
        for hit in option.hits {
            let row = infoRow(symbol: "video.fill", tint: Theme.camera,
                              title: "On route · at \(Format.local(hit.along))",
                              detail: "Passes \(Format.local(hit.distance))" +
                                (hit.camera.facingText.map { " · faces \($0)" } ?? ""))
            row.accessibilityTraits = .button
            row.addGestureRecognizer(ClosureTap { [weak self] in self?.inspect(hit.camera) })
            stack.addArrangedSubview(row)
        }
        let onRoute = Set(option.hits.map(\.camera.id))
        for hit in fastest.hits where !onRoute.contains(hit.camera.id) {
            let row = infoRow(symbol: "video.slash", tint: .secondaryLabel,
                              title: "Avoided by detour",
                              detail: "Would pass \(Format.local(hit.distance)) on the Fastest route")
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
        go(mode == .teleport ? .drive : mode, to: coordinate, label: label)
    }

    /// Moves toward `coordinate` the way `how` says: teleport at once, or plan a route from where
    /// the phone is now.
    private func go(_ how: LocationMode, to coordinate: Coordinate, label: String) {
        setMode(how)
        destination = coordinate
        toField.text = label
        if how == .teleport {
            teleport(to: coordinate, label: label)
            return
        }
        origin = model.currentOrigin
        fromField.text = Self.currentLocationText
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

        presentPlaceMenu(at: coordinate, title: "Dropped pin", label: Format.coordinate(coordinate), point: point) { [weak self] in
            guard let self, let pin = self.droppedPin else { return }
            self.map.removeAnnotation(pin)
            self.droppedPin = nil
        }
    }

    /// What to do with a spot on the map: a dropped pin or a tapped place.
    private func presentPlaceMenu(at coordinate: Coordinate, title: String, label: String, point: CGPoint,
                                  onCancel: @escaping @MainActor () -> Void = {}) {
        var rows: [Modal.Row] = LocationMode.allCases.map { how in
            Modal.Row(title: "\(how.title) here", symbol: how.symbol, tint: how == .teleport ? Theme.simulated : Theme.route) { [weak self] in
                self?.go(how, to: coordinate, label: label)
            }
        }
        rows.append(Modal.Row(title: "Start a route from here", symbol: "arrow.triangle.turn.up.right.diamond.fill") { [weak self] in
            guard let self else { return }
            self.endpointsChanged()
            self.origin = coordinate
            self.fromField.text = label
            self.show(.plan)
        })
        rows.append(Modal.Row(title: "Save pin…", symbol: "mappin.and.ellipse", tint: .systemIndigo) { [weak self] in
            self?.promptSavePin(at: coordinate)
        })
        rows.append(Modal.Row(title: "Schedule a trip here…", symbol: "calendar.badge.clock", tint: .systemOrange) { [weak self] in
            self?.presentSchedule(name: label, destination: coordinate)
        })
        rows.append(Modal.Row(title: "Report a camera here…", symbol: "video.badge.plus", tint: Theme.camera) { [weak self] in
            self?.promptReportCamera(at: coordinate)
        })
        for kind in [PinKind.home, .work] {
            rows.append(Modal.Row(title: "Save as \(kind.title)", symbol: kind.symbol, tint: .systemGreen) { [weak self] in
                self?.model.savePlace(named: kind.title, at: coordinate, kind: kind)
            })
        }
        Modal.menu(from: self, symbol: "mappin.circle.fill", tint: Theme.simulated, title: title,
                   message: Format.coordinate(coordinate), rows: rows, onCancel: onCancel)
    }

    @objc private func privacyTapped() { presentSettings(privacy: true) }

    private func recenter() {
        if let option = selectedOption, case .options = stage {
            fitSelectedRoute(option)
        } else {
            // The simulated position when there is one, else the real one.
            map.setRegion(MKCoordinateRegion(center: model.currentOrigin.cl,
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
        if case .explore = stage { show(.plan) } else { endpointsChanged() }
        textField.becomeFirstResponder()
        if textField === fromField { origin = nil } else { destination = nil }
        sheet.move(to: .expanded)
        updateSuggestions(for: textField)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if suggestingFor === textField { hideSuggestions() }
    }

    /// Resolve both fields (coordinates, or a place name through Apple's search), then plan.
    private func findRoutes() {
        view.endEditing(true)
        planTask?.cancel()
        show(.loading("Finding the place…"))
        let how = mode
        let generation = model.planningGeneration
        // Snapshot the endpoints: later edits must not change this request.
        let (cachedFrom, fromText) = (origin, fromField.text)
        // "Current location" means where the phone is now, not where an earlier plan started.
        let knownFrom = Self.isCurrentLocationText(fromText) ? nil : cachedFrom
        let (knownTo, toText) = (destination, toField.text)
        planTask = Task { [weak self] in
            guard let self else { return }
            do {
                var from = knownFrom
                // Teleport has no start; the current position stands in.
                if how == .teleport { from = self.model.currentOrigin }
                if from == nil { from = try await self.resolve(fromText, label: "From") }
                try Task.checkCancellation()
                var to = knownTo
                if to == nil { to = try await self.resolve(toText, label: "To") }
                guard let from, let to else { return }
                try Task.checkCancellation()
                if how == .teleport {
                    self.destination = to
                    self.teleport(to: to, label: toText ?? Format.coordinate(to))
                    return
                }
                self.origin = from
                self.destination = to
                self.model.lastOrigin = from
                let options: [ScoredRoute]
                var walkedOnRoads = false
                if how == .fly {
                    // No network: a flight is a straight line.
                    guard let flight = self.flightOption(from: from, to: to) else {
                        self.show(.failed(message: "Couldn't plan that flight.", offerDemo: false, offerSetup: false))
                        return
                    }
                    options = [flight]
                } else {
                    self.show(.loading(how == .walk ? "Finding a walking route…" : "Comparing routes…"))
                    if how == .walk {
                        // Footpaths when the foot server answers; otherwise the road route, paced
                        // for walking. Walking has no use for camera detours: one direct route.
                        await self.model.session.beforePlan?(from, to)
                        let walked = try await self.model.session.planner.walk(from: from, to: to)
                        options = walked.options.map(Self.paced(for: .walking))
                        walkedOnRoads = !walked.onFoot
                    } else {
                        options = try await self.model.session.compare(from: from, to: to)
                    }
                }
                guard !Task.isCancelled, generation == self.model.planningGeneration, how == self.mode else { return }
                if walkedOnRoads {
                    Toast.show("Footpath routing is unavailable, so this follows roads.",
                               symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: self.view)
                }
                self.options = options
                self.optionsGeneration = generation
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
        if ["current location", "my location", "simulated location"].contains(trimmed.lowercased()) {
            return model.currentOrigin
        }
        // Saved pins first, forgiving of typos ("hme" finds Home).
        let saved = model.places.items
        if let best = PlaceMatcher.rank(query: trimmed, candidates: saved.map(\.name)).first, best.score >= 0.6 {
            return saved[best.index].coordinate
        }
        // Place names go to Apple's search service; coordinates and saved places never leave
        // the device for this step. Settings → Privacy & data says so.
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = map.region
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw LookupError.notFound(trimmed) }
        return item.placemark.coordinate.ghosted
    }

    private func startDrive() {
        guard let option = selectedOption else { return }
        // Options planned before the cameras or buffer changed are stale; plan again instead.
        guard optionsGeneration == model.planningGeneration else {
            findRoutes()
            return
        }
        driveTask?.cancel()
        driveTask = Task { [weak self] in
            guard let self else { return }
            let session = self.model.session
            var startedHere = false
            if session.phase != .ready {
                self.show(.loading("Connecting to this iPhone's location service…"))
                await session.start()
                startedHere = true
            }
            // The person closed the sheet or changed the route while connecting.
            guard !Task.isCancelled, self.view.window != nil, self.presentedViewController == nil else {
                if startedHere { await session.stop() }
                return
            }
            // Cameras or the buffer changed while connecting: plan again rather than drive stale hits.
            guard self.optionsGeneration == self.model.planningGeneration else {
                if startedHere { await session.stop() }
                self.findRoutes()
                return
            }
            guard session.canDrive else {
                let reason: String
                if case .failed(let why) = session.phase { reason = why } else { reason = session.phase.message }
                self.show(.failed(message: reason, offerDemo: false, offerSetup: true))
                return
            }
            if let destination = self.destination, let name = self.toField.text {
                self.model.recordRecent(name: name, coordinate: destination)
            }
            session.drive(option: option, travel: self.mode.travel ?? .driving)
            self.presentDrive(option)
        }
    }

    /// Turn-by-turn directions on the phone's real location. Spoofing is not involved: no
    /// device connection is made and the position shown is the real one.
    private func startNavigation() {
        guard let option = selectedOption else { return }
        guard optionsGeneration == model.planningGeneration else {
            findRoutes()
            return
        }
        guard model.navigationOwner == nil else {
            Toast.show("Another screen (CarPlay) is already navigating.", symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: view)
            return
        }
        guard !model.session.isStreaming else {
            Toast.show("End the simulation first — it replaces your real location.", symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: view)
            return
        }
        if let destination, let name = toField.text {
            model.recordRecent(name: name, coordinate: destination)
        }
        let nav = DriveViewController(model: model, option: option, mode: mode, source: .real)
        nav.onFinish = { [weak self] _ in self?.show(.options) }
        nav.modalPresentationStyle = .fullScreen
        nav.modalTransitionStyle = .crossDissolve
        Haptics.tap()
        present(nav, animated: true)
    }

    private func driveDemo() {
        setMode(.drive)
        loadPath(AppModel.demoRoute, as: .drive, start: true)
    }

    /// Shows `polyline` as the one option, ready to start (or started at once).
    private func loadPath(_ polyline: [Coordinate], as how: LocationMode, start: Bool) {
        guard let first = polyline.first, let last = polyline.last, polyline.count > 1 else { return }
        // Pending lookups and connections belong to an earlier choice.
        planTask?.cancel()
        driveTask?.cancel()
        setMode(how)
        let path = RoutePath(polyline)
        let travel = how.travel ?? .driving
        let candidate = RouteCandidate(polyline: polyline, distanceMeters: path.length,
                                       durationSeconds: path.length / travel.speed)
        guard let option = flightLikeOption(candidate, anchors: [first, last]) else { return }
        origin = first
        destination = last
        fromField.text = Format.coordinate(first)
        toField.text = Format.coordinate(last)
        options = [option]
        optionsGeneration = model.planningGeneration
        selected = option.kind
        drawRoutes(animated: true)
        fitSelectedRoute()
        if start { startDrive() } else { show(.options) }
    }

    /// Scores one candidate against the camera index, so a fixed path gets the same readouts as
    /// a planned one.
    private func flightLikeOption(_ candidate: RouteCandidate, anchors: [Coordinate]) -> ScoredRoute? {
        let analyzer = model.hasCameras
            ? ExposureAnalyzer(index: model.exposureIndex, radius: model.settings.avoidanceRadiusMeters)
            : nil
        return RouteComparison.options(alternatives: [candidate], avoided: nil,
                                       analyzer: analyzer, anchors: anchors).first
    }

    private func flightOption(from: Coordinate, to: Coordinate) -> ScoredRoute? {
        flightLikeOption(StraightLine.candidate(from: from, to: to), anchors: [from, to])
    }

    private static func paced(for travel: TravelMode) -> (ScoredRoute) -> ScoredRoute {
        { option in
            ScoredRoute(kind: option.kind, candidate: option.candidate.paced(for: travel), hits: option.hits,
                        vias: option.vias, sameAs: option.sameAs)
        }
    }

    // MARK: - Teleport and saved things

    /// Connects to the device service if it isn't already. Returns false after showing why not.
    private func connectIfNeeded() async -> Bool {
        let session = model.session
        var startedHere = false
        if session.phase != .ready {
            show(.loading("Connecting to this iPhone's location service…"))
            await session.start()
            startedHere = true
        }
        guard !Task.isCancelled, view.window != nil else {
            // Cancelled while connecting: don't leave a session open for a move that never happens.
            if startedHere { await session.stop() }
            return false
        }
        guard session.phase == .ready else {
            let reason: String
            if case .failed(let why) = session.phase { reason = why } else { reason = session.phase.message }
            show(.failed(message: reason, offerDemo: false, offerSetup: true))
            return false
        }
        return true
    }

    private func teleport(to coordinate: Coordinate, label: String) {
        // A pending lookup for an earlier destination must not teleport after this one.
        planTask?.cancel()
        driveTask?.cancel()
        driveTask = Task { [weak self] in
            guard let self else { return }
            guard await self.connectIfNeeded() else { return }
            do {
                try await self.model.session.teleport(to: coordinate)
                guard !Task.isCancelled else { return }
                self.show(.explore)
                self.map.setRegion(MKCoordinateRegion(center: coordinate.cl, latitudinalMeters: 1500,
                                                      longitudinalMeters: 1500), animated: true)
                Haptics.commit()
                Haptics.success()
                Toast.show("Teleported to \(label)", symbol: "scope", in: self.view)
            } catch {
                guard !Task.isCancelled else { return }
                self.show(.failed(message: Self.describe(error), offerDemo: false, offerSetup: true))
            }
        }
    }

    private func restoreReal() {
        driveTask?.cancel()
        Task { [weak self] in
            guard let self else { return }
            let cleared = await self.model.session.stop()
            if cleared {
                Toast.show("Real location restored", in: self.view)
            } else {
                Toast.show("Couldn't confirm the phone cleared it. Reconnect or restart if the location looks wrong.",
                           symbol: "exclamationmark.triangle.fill", in: self.view)
            }
        }
    }

    // MARK: Scheduled trips

    private func presentSchedule(name: String, destination: Coordinate) {
        let schedule = ScheduleViewController(model: model, name: name, destination: destination) { [weak self] in
            guard let self else { return }
            Toast.show("Trip scheduled", symbol: "clock.badge.checkmark", in: self.view)
        }
        let nav = UINavigationController(rootViewController: schedule)
        if let sheetController = nav.sheetPresentationController {
            sheetController.detents = [.large()]
            sheetController.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    /// Starts any trip whose time has come. Runs every few seconds while the map is showing, so
    /// opening the app after the reminder starts the trip straight away.
    private func startScheduleWatcher() {
        scheduleTask?.cancel()
        scheduleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // While the joystick is in use a due trip waits, rather than taking over from it.
                let result: (due: [ScheduledTrip], missed: [ScheduledTrip]) =
                    self.joystick == nil ? self.model.takeDueTrips() : ([], [])
                if let missed = result.missed.first {
                    Toast.show("Missed “\(missed.name)”: its start time passed while Ghosted was closed.",
                               symbol: "exclamationmark.triangle.fill", in: self.view)
                }
                if let trip = result.due.first {
                    self.go(trip.mode, to: trip.destination, label: trip.name)
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Joystick

    private func toggleJoystick() {
        if let joystick {
            joystick.finish(message: nil)
            return
        }
        driveTask?.cancel()
        driveTask = Task { [weak self] in
            guard let self else { return }
            guard await self.connectIfNeeded() else { return }
            let overlay = JoystickOverlay(session: self.model.session, start: self.model.currentOrigin)
            guard overlay.start() else {
                Toast.show("The location service isn't connected yet.",
                           symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: self.view)
                return
            }
            overlay.onMoved = { [weak self] position in
                self?.map.setCenter(position.cl, animated: false)
            }
            overlay.onFinished = { [weak self, weak overlay] message in
                self?.joystick = nil
                self?.refreshRail()
                Theme.animate({
                    overlay?.alpha = 0
                    overlay?.transform = CGAffineTransform(translationX: 0, y: 40)
                }, completion: { _ in overlay?.removeFromSuperview() })
                if let message {
                    Toast.show(message, symbol: "exclamationmark.triangle.fill", tint: Theme.camera,
                               in: self?.view ?? UIView())
                }
            }
            self.view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                overlay.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                overlay.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            ])
            self.joystick = overlay
            self.refreshRail()
            overlay.alpha = 0
            overlay.transform = CGAffineTransform(translationX: 0, y: 40)
            Theme.animate({
                overlay.alpha = 1
                overlay.transform = .identity
            })
        }
    }

    private func presentSaved() {
        let saved = SavedViewController(model: model) { [weak self] action in
            guard let self else { return }
            switch action {
            case .go(let how, let coordinate, let label):
                self.go(how, to: coordinate, label: label)
            case .replay(let route, let how):
                self.loadPath(route.polyline, as: how, start: false)
            }
        }
        let nav = UINavigationController(rootViewController: saved)
        if let sheetController = nav.sheetPresentationController {
            sheetController.detents = [.medium(), .large()]
            sheetController.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    /// The same actions as the Saved list, for a pin tapped on the map or in the sheet.
    private func presentPinMenu(_ place: SavedLocation) {
        var rows: [Modal.Row] = LocationMode.allCases.map { how in
            Modal.Row(title: "\(how.title) here", symbol: how.symbol) { [weak self] in
                self?.go(how, to: place.coordinate, label: place.name)
            }
        }
        rows.append(Modal.Row(title: "Delete pin", symbol: "trash.fill", destructive: true) { [weak self] in
            self?.model.deletePlace(id: place.id)
        })
        Modal.menu(from: self, symbol: place.resolvedKind.symbol, tint: MapStyle.pinColor(place.resolvedKind),
                   title: place.name, message: Format.coordinate(place.coordinate), rows: rows)
    }

    /// Marks a camera the map is missing. It stays on this iPhone: nothing is uploaded.
    private func promptReportCamera(at coordinate: Coordinate) {
        Modal.prompt(from: self, symbol: "video.badge.plus", tint: Theme.camera, title: "Report a camera",
                     message: "\(Format.coordinate(coordinate))\nIt is added to your map and used for avoidance and alerts. Nothing is sent anywhere.",
                     placeholder: "Note (optional), e.g. on the signal pole", sentences: true,
                     confirmTitle: "Report") { [weak self] note in
            guard let self else { return }
            do {
                try self.model.reportCamera(at: coordinate, direction: nil, note: note)
                self.showCameras = true
                self.refreshCameraPins()
                self.refreshRail()
                Toast.show("Camera added to your map", symbol: "video.fill", in: self.view)
            } catch {
                Toast.show(Self.describe(error), symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: self.view)
            }
        }
    }

    private func promptSavePin(at coordinate: Coordinate) {
        Modal.prompt(from: self, symbol: "mappin.and.ellipse", tint: .systemIndigo, title: "Save pin",
                     message: Format.coordinate(coordinate), placeholder: "Name") { [weak self] name in
            self?.model.savePlace(named: name.isEmpty ? Format.coordinate(coordinate) : name, at: coordinate)
        }
    }

    private func promptSavePath() {
        guard let option = selectedOption, let from = origin, let to = destination else { return }
        let suggestion = [fromField.text, toField.text].compactMap { $0 }.joined(separator: " → ")
        Modal.prompt(from: self, symbol: "bookmark.fill", tint: .systemIndigo, title: "Save as favourite path",
                     message: "\(mode.title) · \(Format.local(option.distanceMeters))", placeholder: "Name",
                     text: suggestion, sentences: true) { [weak self] typed in
            guard let self else { return }
            do {
                let saved = try self.model.savePath(named: typed.isEmpty ? "Path \(Date().formatted(date: .abbreviated, time: .shortened))" : typed,
                                                    mode: self.mode, option: option, origin: from, destination: to)
                Toast.show("Saved “\(saved.name)”", symbol: "bookmark.fill", in: self.view)
            } catch {
                Toast.show("Couldn't save: \(Self.describe(error))", symbol: "exclamationmark.triangle.fill", in: self.view)
            }
        }
    }

    // MARK: - Position markers and pins

    /// Real dot and simulated marker, side by side whenever both exist.
    private func refreshLocationMarkers() {
        let p = model.presentation
        if let real = p.real {
            realMarker.coordinate = real.coordinate.cl
            let live = p.realIsLive()
            if live != realMarkerWasLive, realMarkerOnMap {
                // The dot changes look (live → last known), so it must be rebuilt.
                map.removeAnnotation(realMarker)
                realMarkerOnMap = false
            }
            realMarker.isLive = live
            realMarkerWasLive = live
            if !realMarkerOnMap {
                map.addAnnotation(realMarker)
                realMarkerOnMap = true
            }
        } else if realMarkerOnMap {
            map.removeAnnotation(realMarker)
            realMarkerOnMap = false
        }

        if let simulated = p.simulated {
            if let marker = simMarker {
                marker.coordinate = simulated.cl
            } else {
                let marker = MKPointAnnotation()
                marker.coordinate = simulated.cl
                marker.title = MapStyle.positionTitle
                map.addAnnotation(marker)
                simMarker = marker
            }
        } else if let marker = simMarker {
            map.removeAnnotation(marker)
            simMarker = nil
        }
    }

    private func refreshPins() {
        map.removeAnnotations(map.annotations.filter { $0 is PinAnnotation })
        map.addAnnotations(model.places.items.map(PinAnnotation.init))
    }

    private func presentDrive(_ option: ScoredRoute) {
        let drive = DriveViewController(model: model, option: option, mode: mode)
        drive.onFinish = { [weak self] restored in
            guard let self else { return }
            self.show(.options)
            if restored { Toast.show("Real location restored", in: self.view) }
        }
        drive.modalPresentationStyle = .fullScreen
        drive.modalTransitionStyle = .crossDissolve
        Haptics.tap()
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
        let inspector = CameraInspectorViewController(camera: camera, status: status,
                                                      reported: model.cameraReports.items.first { $0.id == camera.id }) { [weak self] id in
            guard let self else { return }
            do {
                try self.model.removeReportedCamera(id: id)
                self.refreshCameraPins()
                Toast.show("Report removed", in: self.view)
            } catch {
                Toast.show(Self.describe(error), symbol: "exclamationmark.triangle.fill", tint: Theme.camera, in: self.view)
            }
        }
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
        } else if let pin = annotation as? PinAnnotation {
            mapView.deselectAnnotation(pin, animated: false)
            presentPinMenu(pin.place)
        } else if let bubble = annotation as? RouteBubbleAnnotation {
            mapView.deselectAnnotation(bubble, animated: false)
            select(bubble.kind)
        } else if let place = annotation as? MKMapFeatureAnnotation {
            mapView.deselectAnnotation(place, animated: false)
            let name = place.title ?? "Place"
            presentPlaceMenu(at: place.coordinate.ghosted, title: name, label: name,
                             point: mapView.convert(place.coordinate, toPointTo: mapView))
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
