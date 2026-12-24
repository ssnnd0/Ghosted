// Drive mode: full-screen, Apple Maps style. iOS-only.
// Design: docs/UI-DESIGN.md, screens 4–5; mock docs/ui/final.html.

#if os(iOS)
import MapKit
import UIKit
import GhostedCore

/// Follows the simulated position on a tilted, heading-up dark map.
///
/// The top banner shows the next turn when the routing provider returned maneuver steps, and
/// otherwise the next camera. It never shows invented turn instructions.
///
/// Two sources drive it. `.simulated` follows the position Ghosted streams to the phone;
/// `.real` follows the phone's own GPS, so it works as ordinary navigation with nothing spoofed.
@MainActor
final class DriveViewController: UIViewController, MKMapViewDelegate {

    /// Called after the drive screen closes. `true` when the real location was restored.
    var onFinish: ((Bool) -> Void)?

    enum Source { case simulated, real }

    private let model: AppModel
    private var option: ScoredRoute
    private var total: Double
    private let source: Source
    private var guide: NavigationGuide
    private var guideState: GuidanceState?
    private let voice = NavigationVoice()
    private var rerouting = false
    private var lastRerouteAt = Date.distantPast
    private var lastReal: Coordinate?
    private var routeOverlay: MKOverlay?

    private let map = MKMapView()
    /// The car the camera follows: red while simulating, blue on real GPS.
    private lazy var car = CarAnnotation(kind: source == .real ? .real : .simulated)
    /// During a simulated drive, the phone's last real fix as a blue car.
    private let realCar = CarAnnotation(kind: .real)

    private let banner = Theme.panel(cornerRadius: 0)
    private let bannerIcon = UIImageView()
    private let bannerTitle = Theme.label(nil, .title2, .bold, color: .white, lines: 2)
    private let bannerDetail = Theme.label(nil, .footnote, .medium, color: UIColor.white.withAlphaComponent(0.8))
    private let alertStrip = UIView()
    private let alertLabel = Theme.label(nil, .footnote, .semibold, color: .black)

    private let sign = UIView()
    private let signCount = Theme.label("0", .title2, .heavy, color: .black, lines: 1)
    private let progressBar = ExposureBarView(axis: .vertical)
    private let speedBadge = Theme.panel(cornerRadius: 16)
    private let speedValue = Theme.label("0", .title1, .heavy, lines: 1)
    private let speedUnit = Theme.label(nil, .caption2, .semibold, color: .secondaryLabel, lines: 1)
    private var stats = TripStats()
    private let usesMph = Format.usesMilesPerHour(regionCode: Locale.current.region?.identifier)

    private let bottomBar = Theme.panel(cornerRadius: 22)
    private let arrivalLabel = Theme.label(nil, .title3, .bold, lines: 1)
    private let metaLabel = Theme.label(nil, .caption1, color: .secondaryLabel, lines: 1)
    private var endButton: UIButton!
    private var pauseButton: UIButton!
    private var speedButton: UIButton!
    private var voiceButton: UIButton!

    private var along: Double = 0
    private var paused = false
    private var multiplier: Double
    private var ended = false
    private var firstFix = true
    private var enteredOnce = false
    private var lastManeuver: String?
    private var alertHideTask: Task<Void, Never>?

    private let mode: LocationMode

    init(model: AppModel, option: ScoredRoute, mode: LocationMode = .drive, source: Source = .simulated) {
        self.model = model
        self.option = option
        self.mode = mode
        self.source = source
        self.guide = NavigationGuide(route: option.candidate)
        self.total = max(RoutePath(option.candidate.polyline).length, 1)
        self.multiplier = model.settings.speedMultiplier
        super.init(nibName: nil, bundle: nil)
        // Dark map by default in Drive mode.
        overrideUserInterfaceStyle = .dark
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        buildMap()
        model.observeCar(self) { [weak self] in self?.refreshCars() }
        buildBanner()
        buildSignAndProgress()
        buildRightControls()
        buildBottomBar()
        if source == .simulated, model.real.fix != nil { buildLegend() }
        voice.enabled = model.settings.speakAlerts
        switch source {
        case .simulated:
            bindSession()
            model.session.setMultiplier(multiplier)
        case .real:
            pauseButton.isHidden = true
            speedButton.isHidden = true
            endButton.configuration?.title = "End"
            model.navigationOwner = self
            model.real.start()
            model.real.setNavigating(true)
            model.observeLocation(self) { [weak self] in self?.realFixChanged() }
            if model.real.access == .denied {
                bannerIcon.image = UIImage(systemName: "location.slash.fill")
                bannerIcon.tintColor = Theme.danger
                bannerTitle.text = "Location is off"
                bannerDetail.text = "Allow location for Ghosted in Settings to get directions."
            }
        }
        if source == .simulated || model.real.access != .denied { render(remaining: total) }
        UIApplication.shared.isIdleTimerDisabled = true
        // A stored fix from an earlier session is not a position to steer by; wait for a live one.
        if source == .real { realFixChanged() }
    }

    /// The chrome arrives the way Apple Maps' does: the banner drops from the top edge, the
    /// bottom bar rises, the sign and progress bar fade in behind them.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !enteredOnce, !UIAccessibility.isReduceMotionEnabled else { enteredOnce = true; return }
        enteredOnce = true
        let up = CGAffineTransform(translationX: 0, y: 80)
        let down = CGAffineTransform(translationX: 0, y: -banner.bounds.height)
        banner.transform = down
        bottomBar.transform = up
        sign.alpha = 0
        progressBar.alpha = 0
        Theme.animate({
            self.banner.transform = .identity
            self.bottomBar.transform = .identity
            self.sign.alpha = 1
            self.progressBar.alpha = 1
        })
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { releaseRealNavigation() }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Layout

    private func buildMap() {
        map.translatesAutoresizingMaskIntoConstraints = false
        map.delegate = self
        MapStyle.configure(map, driving: true, traffic: model.showsTraffic)
        if model.satelliteMap {
            map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
        }
        map.isPitchEnabled = true
        map.register(CarMarkerView.self, forAnnotationViewWithReuseIdentifier: CarMarkerView.reuse)
        view.addSubview(map)
        NSLayoutConstraint.activate([
            map.topAnchor.constraint(equalTo: view.topAnchor),
            map.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            map.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let line = MapStyle.line(option.candidate.polyline, tag: "drive")
        routeOverlay = line
        map.addOverlay(line, level: .aboveRoads)
        map.addAnnotations(option.hits.map { CameraAnnotation($0.camera) })
        if let first = option.candidate.polyline.first {
            let heading = option.candidate.polyline.count > 1
                ? Geo.bearing(first, option.candidate.polyline[1]) : 0
            car.coordinate = first.cl
            car.heading = heading
            map.addAnnotation(car)
            follow(first, heading: heading, animated: false)
        }
        if source == .simulated, let fix = model.real.fix {
            // iOS hands every app the simulated position while it runs, so this is the last
            // real fix from before the drive.
            realCar.coordinate = fix.coordinate.cl
            realCar.heading = fix.course
            realCar.isLive = false
            map.addAnnotation(realCar)
        }
    }

    /// Which car is which, while both can be on screen.
    private func buildLegend() {
        func item(_ color: UIColor, _ text: String) -> UIView {
            let dot = UIView()
            dot.backgroundColor = color
            dot.layer.cornerRadius = 4
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            let row = UIStackView(arrangedSubviews: [dot, Theme.label(text, .caption2, .semibold, color: .white, lines: 1)])
            row.spacing = 5
            row.alignment = .center
            return row
        }
        let legend = UIStackView(arrangedSubviews: [item(Theme.simulated, "Simulated"), item(Theme.realPosition, "You")])
        legend.spacing = 12
        let pill = UIView()
        pill.backgroundColor = UIColor(white: 0.08, alpha: 0.85)
        pill.layer.cornerRadius = 12
        pill.translatesAutoresizingMaskIntoConstraints = false
        legend.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(legend)
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            legend.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            legend.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
            legend.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            legend.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -10),
        ])
        legend.isAccessibilityElement = true
        legend.accessibilityLabel = "Red car: simulated position. Blue car: your real position."
    }

    private func buildBanner() {
        // Flush with the top edge, as in Apple Maps.
        banner.backgroundColor = UIColor(white: 0.08, alpha: 0.92)
        view.addSubview(banner)
        bannerIcon.tintColor = Theme.camera
        bannerIcon.contentMode = .scaleAspectFit
        bannerIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .bold)
        bannerIcon.translatesAutoresizingMaskIntoConstraints = false
        bannerTitle.font = Theme.digits(.title2, .bold)
        let text = UIStackView(arrangedSubviews: [bannerTitle, bannerDetail])
        text.axis = .vertical
        text.spacing = 2
        let row = UIStackView(arrangedSubviews: [bannerIcon, text])
        row.spacing = 14
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        banner.contentView.addSubview(row)
        banner.isAccessibilityElement = true
        banner.accessibilityTraits = .updatesFrequently

        alertStrip.backgroundColor = Theme.camera
        alertStrip.layer.cornerRadius = 12
        alertStrip.layer.cornerCurve = .continuous
        alertStrip.translatesAutoresizingMaskIntoConstraints = false
        alertStrip.alpha = 0
        alertLabel.translatesAutoresizingMaskIntoConstraints = false
        alertStrip.addSubview(alertLabel)
        view.addSubview(alertStrip)

        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: view.topAnchor),
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            row.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: banner.contentView.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: banner.contentView.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: banner.contentView.trailingAnchor, constant: -20),
            bannerIcon.widthAnchor.constraint(equalToConstant: 44),

            alertStrip.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 8),
            alertStrip.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            alertStrip.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            alertLabel.topAnchor.constraint(equalTo: alertStrip.topAnchor, constant: 10),
            alertLabel.bottomAnchor.constraint(equalTo: alertStrip.bottomAnchor, constant: -10),
            alertLabel.leadingAnchor.constraint(equalTo: alertStrip.leadingAnchor, constant: 14),
            alertLabel.trailingAnchor.constraint(equalTo: alertStrip.trailingAnchor, constant: -14),
        ])
    }

    private func buildSignAndProgress() {
        // Road-sign style badge, like Apple Maps' speed limit sign.
        sign.backgroundColor = .white
        sign.layer.cornerRadius = 10
        sign.layer.borderWidth = 3
        sign.layer.borderColor = UIColor.black.cgColor
        sign.translatesAutoresizingMaskIntoConstraints = false
        let caption = Theme.label("CAMERAS\nAHEAD", .caption2, .heavy, color: .black)
        caption.textAlignment = .center
        signCount.textAlignment = .center
        signCount.font = Theme.digits(.title2, .heavy)
        let stack = UIStackView(arrangedSubviews: [caption, signCount])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        sign.addSubview(stack)
        sign.isAccessibilityElement = true
        view.addSubview(sign)

        progressBar.configure(total: total, hits: option.hits)
        view.addSubview(progressBar)

        // Current speed, like a car's speedometer. Simulated drives show the pace being streamed.
        speedValue.font = Theme.digits(.title1, .heavy)
        speedValue.textAlignment = .center
        speedUnit.textAlignment = .center
        speedUnit.text = Format.speed(0, mph: usesMph).unit
        let speedStack = UIStackView(arrangedSubviews: [speedValue, speedUnit])
        speedStack.axis = .vertical
        speedStack.spacing = 0
        speedStack.translatesAutoresizingMaskIntoConstraints = false
        speedBadge.contentView.addSubview(speedStack)
        speedBadge.isAccessibilityElement = true
        speedBadge.accessibilityLabel = "Current speed"
        speedBadge.accessibilityValue = "0 \(speedUnit.text ?? "")"
        view.addSubview(speedBadge)
        NSLayoutConstraint.activate([
            speedStack.topAnchor.constraint(equalTo: speedBadge.contentView.topAnchor, constant: 8),
            speedStack.bottomAnchor.constraint(equalTo: speedBadge.contentView.bottomAnchor, constant: -8),
            speedStack.leadingAnchor.constraint(equalTo: speedBadge.contentView.leadingAnchor, constant: 10),
            speedStack.trailingAnchor.constraint(equalTo: speedBadge.contentView.trailingAnchor, constant: -10),
            speedBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 68),
            speedBadge.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: sign.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: sign.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: sign.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: sign.trailingAnchor, constant: -6),
            sign.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 64),
            sign.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            sign.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),

            progressBar.topAnchor.constraint(equalTo: sign.bottomAnchor, constant: 16),
            progressBar.centerXAnchor.constraint(equalTo: sign.centerXAnchor),
        ])
    }

    private func buildRightControls() {
        voiceButton = Theme.roundButton(symbol: "speaker.wave.2.fill", label: "Spoken alerts") { [weak self] in
            self?.toggleVoice()
        }
        pauseButton = Theme.roundButton(symbol: "pause.fill", label: "Pause") { [weak self] in
            self?.togglePause()
        }
        speedButton = Theme.roundButton(symbol: "gauge.with.dots.needle.67percent", label: "Simulation speed") {}
        speedButton.menu = speedMenu()
        speedButton.showsMenuAsPrimaryAction = true

        let panel = Theme.panel(cornerRadius: 22)
        let stack = UIStackView(arrangedSubviews: [voiceButton, separator(), speedButton, separator(), pauseButton])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(stack)
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor),
            panel.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 64),
            panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])
        refreshVoice()
    }

    private func buildBottomBar() {
        view.addSubview(bottomBar)
        arrivalLabel.font = Theme.digits(.title3, .bold)
        metaLabel.font = Theme.digits(.caption1)
        let text = UIStackView(arrangedSubviews: [arrivalLabel, metaLabel])
        text.axis = .vertical
        text.spacing = 1
        endButton = Theme.button("End", symbol: nil, kind: .destructive) { [weak self] in self?.confirmEnd() }
        endButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        let row = UIStackView(arrangedSubviews: [text, endButton])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: bottomBar.contentView.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomBar.contentView.bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: bottomBar.contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: bottomBar.contentView.trailingAnchor, constant: -12),
            bottomBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            bottomBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            progressBar.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -24),
            speedBadge.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -12),
        ])
    }

    private func speedMenu() -> UIMenu {
        let choices: [Double] = [1, 2, 5, 10, 25]
        return UIMenu(title: "Simulation speed", children: choices.map { value in
            UIAction(title: Format.multiplier(value), state: value == multiplier ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.multiplier = value
                self.model.session.setMultiplier(value)
                self.model.update { $0.speedMultiplier = value }
                self.speedButton.menu = self.speedMenu()
                self.render(remaining: self.total - self.along)
            }
        })
    }

    // MARK: - Session

    private func bindSession() {
        let session = model.session
        session.onProgress = { [weak self] update in self?.apply(update) }
        session.onAlert = { [weak self] alert in self?.showAlert(alert) }
        session.onDriveEnded = { [weak self] ending in self?.driveEnded(ending) }
    }

    private func unbindSession() {
        let session = model.session
        session.onProgress = nil
        session.onAlert = nil
        session.onDriveEnded = nil
    }

    private func showSpeed(_ metersPerSecond: Double?) {
        if let metersPerSecond { stats.record(speed: metersPerSecond) }
        let shown = Format.speed(metersPerSecond ?? 0, mph: usesMph)
        speedValue.text = "\(shown.value)"
        speedBadge.accessibilityValue = "\(shown.value) \(shown.unit)"
    }

    private func apply(_ update: MovementUpdate) {
        showSpeed(paused ? 0 : update.speed)
        along = max(0, total - update.distanceRemaining)
        car.coordinate = update.coordinate.cl
        car.heading = update.bearing
        follow(update.coordinate, heading: update.bearing, animated: !firstFix)
        refreshCars()
        firstFix = false
        guideState = guide.update(position: update.coordinate)
        speakIfDue()
        render(remaining: update.distanceRemaining)
    }

    // MARK: Real GPS

    private func realFixChanged() {
        // A stale or very rough fix would drag the arrow around; wait for a usable one.
        guard source == .real, !ended, let here = model.guidanceFix else { return }
        handleReal(here)
    }

    private func handleReal(_ coordinate: Coordinate) {
        // Speed follows every fix, even ones too close to the last to move the map.
        showSpeed(model.real.fix?.speed)
        var heading = 0.0
        if let last = lastReal, Geo.haversine(last, coordinate) > 4 {
            heading = Geo.bearing(last, coordinate)
        } else if lastReal != nil {
            return
        } else if option.candidate.polyline.count > 1 {
            heading = Geo.bearing(option.candidate.polyline[0], option.candidate.polyline[1])
        }
        lastReal = coordinate
        car.coordinate = coordinate.cl
        car.heading = model.real.fix?.course ?? heading
        follow(coordinate, heading: car.heading ?? heading, animated: !firstFix)
        refreshCars()
        firstFix = false
        let state = guide.update(position: coordinate)
        guideState = state
        along = max(0, total - state.remainingMeters)
        speakIfDue()
        if state.hasArrived {
            realArrived()
            return
        }
        if state.isOffRoute { rerouteFromCurrentPosition(coordinate) }
        render(remaining: state.remainingMeters)
    }

    private func realArrived() {
        guard !ended else { return }
        driveEnded(.finished)
        voice.speak("You have arrived")
    }

    /// Plans a new route from where the phone is now to the same destination.
    private func rerouteFromCurrentPosition(_ from: Coordinate) {
        guard !rerouting, Date().timeIntervalSince(lastRerouteAt) > 10,
              let destination = option.candidate.polyline.last else { return }
        rerouting = true
        lastRerouteAt = Date()
        bannerIcon.image = UIImage(systemName: "arrow.triangle.2.circlepath")
        bannerIcon.tintColor = .white
        bannerTitle.text = "Rerouting…"
        bannerDetail.text = "You left the planned route."
        Task { [weak self] in
            guard let self else { return }
            let planned = try? await self.model.session.planner.plan(from: from, to: destination)
            self.rerouting = false
            guard !self.ended else { return }
            if let planned {
                self.adopt(planned)
            } else {
                // Say so, and stop presenting the old route's turns as current.
                self.guideState = nil
                self.bannerIcon.image = UIImage(systemName: "exclamationmark.triangle.fill")
                self.bannerIcon.tintColor = Theme.camera
                self.bannerTitle.text = "Can't reroute"
                self.bannerDetail.text = "You're off the planned route and no new route came back. Retrying…"
                self.banner.accessibilityLabel = "Can't reroute. You're off the planned route."
            }
        }
    }

    private func adopt(_ planned: PlannedRoute) {
        let candidate = RouteCandidate(polyline: planned.polyline, distanceMeters: planned.distanceMeters,
                                       durationSeconds: planned.durationSeconds, steps: planned.steps)
        let path = RoutePath(planned.polyline)
        let analyzer = ExposureAnalyzer(index: model.exposureIndex, radius: model.settings.avoidanceRadiusMeters)
        let hits = model.hasCameras ? analyzer.hits(along: path, ignoringNear: []) : []
        option = ScoredRoute(kind: option.kind, candidate: candidate, hits: hits, vias: planned.viaWaypoints)
        guide = NavigationGuide(route: candidate)
        total = max(path.length, 1)
        progressBar.configure(total: total, hits: hits)
        along = 0
        if let old = routeOverlay { map.removeOverlay(old) }
        let line = MapStyle.line(planned.polyline, tag: "drive")
        routeOverlay = line
        map.addOverlay(line, level: .aboveRoads)
        guideState = nil
        voice.speak("Route updated")
        // Redraw from the new route even if the phone has not moved since the last fix.
        render(remaining: guide.totalMeters)
        if let here = lastReal { lastReal = nil; handleReal(here) }
    }

    private func speakIfDue() {
        guard let prompt = guideState?.prompt,
              option.candidate.steps.indices.contains(prompt.stepIndex) else { return }
        voice.enabled = model.settings.speakAlerts
        voice.speak(NavigationSpeech.text(for: prompt, step: option.candidate.steps[prompt.stepIndex]))
    }

    /// Heading-up, tilted camera that follows the simulated position.
    private func follow(_ coordinate: Coordinate, heading: Double, animated: Bool) {
        // Closer on foot, higher in the air.
        let (distance, pitch): (Double, Double) = {
            switch mode {
            case .walk: return (250, 60)
            case .fly: return (6000, 35)
            default: return (700, 60)
            }
        }()
        let camera = MKMapCamera(lookingAtCenter: coordinate.cl, fromDistance: distance, pitch: pitch, heading: heading)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 1, delay: 0, options: [.curveLinear, .beginFromCurrentState],
                           animations: { self.map.camera = camera }, completion: nil)
        } else {
            map.camera = camera
        }
    }

    private func render(remaining: Double) {
        let ahead = option.hits.filter { $0.along > along + 5 }
        if rerouting, source == .real {
            // The rerouting message stays until the new route arrives.
        } else if let state = guideState, let step = state.next, !ended {
            // A new maneuver cross-dissolves; the distance counting down does not flash.
            if lastManeuver != step.symbolName {
                lastManeuver = step.symbolName
                Theme.crossfade(banner, duration: 0.25) { self.bannerIcon.image = UIImage(systemName: step.symbolName) }
            }
            bannerIcon.image = UIImage(systemName: step.symbolName)
            bannerIcon.tintColor = .white
            bannerTitle.text = step.kind == .arrive && state.distanceToNextMeters < 30
                ? "Arrive" : Format.distance(state.distanceToNextMeters)
            var detail = step.instruction
            if let then = state.following, then.kind != .arrive, state.distanceToNextMeters < 250 {
                detail += " · then \(then.instruction.prefix(1).lowercased() + then.instruction.dropFirst())"
            }
            bannerDetail.text = detail
        } else if let next = ahead.first {
            bannerIcon.image = UIImage(systemName: "video.fill")
            bannerIcon.tintColor = Theme.camera
            bannerTitle.text = "Camera in \(Format.distance(next.along - along))"
            bannerDetail.text = "Passes \(Format.distance(next.distance))" +
                (next.camera.facingText.map { " · faces \($0)" } ?? "")
        } else if !ended {
            bannerIcon.image = UIImage(systemName: "checkmark.shield.fill")
            bannerIcon.tintColor = .systemGreen
            bannerTitle.text = "No cameras ahead"
            bannerDetail.text = "\(Format.distance(remaining)) to destination"
        }
        banner.accessibilityLabel = [bannerTitle.text, bannerDetail.text].compactMap { $0 }.joined(separator: ", ")

        Theme.setText(signCount, "\(ahead.count)")
        sign.accessibilityLabel = "\(ahead.count) cameras ahead"
        progressBar.setProgress(CGFloat(along / total))

        // Remaining time scales with the route's own estimate and the simulation speed.
        let speed = source == .simulated ? max(multiplier, 0.1) : 1
        let seconds = option.durationSeconds * (remaining / total) / speed
        let arrival = Date().addingTimeInterval(seconds)
        arrivalLabel.text = arrival.formatted(date: .omitted, time: .shortened)
        metaLabel.text = [Format.duration(seconds), Format.distance(remaining),
                          Format.count(ahead.count, "camera")]
            .joined(separator: " · ") + (source == .simulated ? " · \(Format.multiplier(multiplier))" : "")
        arrivalLabel.accessibilityLabel = "Arrival \(arrivalLabel.text ?? "")"
    }

    /// The camera alert scales in, holds, and leaves on its own. Speech and haptics come from
    /// ProximityAlertManager.
    private func showAlert(_ alert: ProximityAlertManager.Alert) {
        alertLabel.text = "Camera \(Format.distance(alert.distance)) ahead" +
            (alert.camera.facingText.map { " · faces \($0)" } ?? "")
        if alertStrip.alpha < 0.5 { Haptics.warning() }
        alertStrip.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        Theme.animate({
            self.alertStrip.alpha = 1
            self.alertStrip.transform = .identity
        })
        UIAccessibility.post(notification: .announcement, argument: alertLabel.text)
        alertHideTask?.cancel()
        alertHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            Theme.animate({
                self.alertStrip.alpha = 0
                self.alertStrip.transform = CGAffineTransform(scaleX: 0.95, y: 0.95)
            })
        }
    }

    private func driveEnded(_ ending: RouteStreamer.Ending) {
        ended = true
        showSpeed(0)
        pauseButton.isEnabled = false
        speedButton.isEnabled = false
        switch ending {
        case .finished:
            bannerIcon.image = UIImage(systemName: "flag.checkered")
            bannerIcon.tintColor = .systemGreen
            Haptics.success()
            bannerTitle.text = "Arrived"
            bannerDetail.text = source == .real
                ? "You have reached your destination."
                : "The simulated position is holding at the destination."
            if stats.hasData {
                let top = Format.speed(stats.topSpeed, mph: usesMph), avg = Format.speed(stats.averageSpeed, mph: usesMph)
                bannerDetail.text = (bannerDetail.text ?? "") + " Top \(top.value) \(top.unit), average \(avg.value)."
            }
            render(remaining: 0)
        case .failed(let reason):
            // Say what failed instead of freezing the map.
            bannerIcon.image = UIImage(systemName: "exclamationmark.octagon.fill")
            bannerIcon.tintColor = Theme.danger
            Haptics.warning()
            bannerTitle.text = "Location stream stopped"
            bannerDetail.text = reason
        }
        endButton.configuration?.title = "Done"
        let spoken = [bannerTitle.text, bannerDetail.text].compactMap { $0 }.joined(separator: ", ")
        banner.accessibilityLabel = spoken
        UIAccessibility.post(notification: .announcement, argument: spoken)
    }

    // MARK: - Controls

    private func togglePause() {
        paused.toggle()
        if paused { showSpeed(0) }
        if paused { model.session.pause() } else { model.session.resume() }
        Theme.crossfade(pauseButton, duration: 0.15) {
            self.pauseButton.configuration?.image = UIImage(systemName: self.paused ? "play.fill" : "pause.fill")
        }
        pauseButton.accessibilityLabel = paused ? "Resume" : "Pause"
    }

    private func toggleVoice() {
        model.update { $0.speakAlerts.toggle() }
        refreshVoice()
    }

    private func refreshVoice() {
        let on = model.settings.speakAlerts
        voiceButton.configuration?.image = UIImage(systemName: on ? "speaker.wave.2.fill" : "speaker.slash.fill")
        voiceButton.accessibilityValue = on ? "On" : "Off"
    }

    private func confirmEnd() {
        let real = source == .real
        Modal.confirm(from: self, symbol: real ? "location.fill" : "location.slash.fill", tint: Theme.danger,
                      title: real ? "End navigation?" : "End \(mode.title.lowercased())?",
                      message: real ? "Directions stop. Nothing was simulated."
                                    : "\(AppName.current) stops simulating and your real location comes back.",
                      actions: [
                        Modal.Action(title: real ? "End navigation" : "End \(mode.title)", style: .destructive) { [weak self] in self?.end() },
                        Modal.Action(title: "Keep going", style: .cancel) {},
                      ])
    }

    private func releaseRealNavigation() {
        guard source == .real else { return }
        model.real.setNavigating(false)
        if model.navigationOwner === self { model.navigationOwner = nil }
    }

    private func end() {
        voice.stop()
        releaseRealNavigation()
        if source == .real {
            alertHideTask?.cancel()
            let finish = onFinish
            dismiss(animated: true) { finish?(false) }
            return
        }
        unbindSession()
        alertHideTask?.cancel()
        Task { [weak self] in
            guard let self else { return }
            // `stop()` clears the simulated position so every app sees real GPS again.
            await self.model.session.stop()
            Haptics.tap()
            let finish = self.onFinish
            self.dismiss(animated: true) { finish?(true) }
        }
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        MapStyle.renderer(for: overlay, selectedTag: "drive")
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        if let car = annotation as? CarAnnotation {
            let v = MapStyle.reuse(CarMarkerView.reuse, for: car, on: mapView) { CarMarkerView(annotation: $0, reuseIdentifier: $1) }
            v.update(for: car, mapHeading: mapView.camera.heading, mapPitch: mapView.camera.pitch)
            return v
        }
        return MapStyle.view(for: annotation, on: mapView, selectedKind: nil)
    }

    /// Keeps both cars lying on the road as the camera turns and tilts.
    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { refreshCars() }

    private func refreshCars() {
        for annotation in [car, realCar] {
            (map.view(for: annotation) as? CarMarkerView)?
                .update(for: annotation, mapHeading: map.camera.heading, mapPitch: map.camera.pitch)
        }
    }
}
#endif
