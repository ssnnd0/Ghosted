// Drive mode: full-screen, Apple Maps style. iOS-only.
// Design: docs/UI-DESIGN.md, screens 4–5; mock docs/ui/final.html.

#if os(iOS)
import MapKit
import UIKit
import GhostedCore

/// Follows the simulated position on a tilted, heading-up dark map.
///
/// The top banner shows the next camera, because the routing providers' maneuver steps are not
/// parsed yet (docs/UI-DESIGN.md, "Dependencies"). It never shows invented turn instructions.
@MainActor
final class DriveViewController: UIViewController, MKMapViewDelegate {

    /// Called after the drive screen closes. `true` when the real location was restored.
    var onFinish: ((Bool) -> Void)?

    private let model: AppModel
    private let option: ScoredRoute
    private let total: Double

    private let map = MKMapView()
    private let position = MKPointAnnotation()

    private let banner = Theme.panel(cornerRadius: 0)
    private let bannerIcon = UIImageView()
    private let bannerTitle = Theme.label(nil, .title2, .bold, color: .white, lines: 2)
    private let bannerDetail = Theme.label(nil, .footnote, .medium, color: UIColor.white.withAlphaComponent(0.8))
    private let alertStrip = UIView()
    private let alertLabel = Theme.label(nil, .footnote, .semibold, color: .black)

    private let sign = UIView()
    private let signCount = Theme.label("0", .title2, .heavy, color: .black, lines: 1)
    private let progressBar = ExposureBarView(axis: .vertical)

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
    private var alertHideTask: Task<Void, Never>?

    private let mode: LocationMode

    init(model: AppModel, option: ScoredRoute, mode: LocationMode = .drive) {
        self.model = model
        self.option = option
        self.mode = mode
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
        buildBanner()
        buildSignAndProgress()
        buildRightControls()
        buildBottomBar()
        bindSession()
        model.session.setMultiplier(multiplier)
        render(remaining: total)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Layout

    private func buildMap() {
        map.translatesAutoresizingMaskIntoConstraints = false
        map.delegate = self
        MapStyle.configure(map, driving: true)
        if model.satelliteMap {
            map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
        }
        map.isPitchEnabled = true
        view.addSubview(map)
        NSLayoutConstraint.activate([
            map.topAnchor.constraint(equalTo: view.topAnchor),
            map.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            map.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        map.addOverlay(MapStyle.line(option.candidate.polyline, tag: "drive"), level: .aboveRoads)
        map.addAnnotations(option.hits.map { CameraAnnotation($0.camera) })
        if let first = option.candidate.polyline.first {
            position.coordinate = first.cl
            position.title = MapStyle.positionTitle
            map.addAnnotation(position)
            let heading = option.candidate.polyline.count > 1
                ? Geo.bearing(first, option.candidate.polyline[1]) : 0
            follow(first, heading: heading, animated: false)
        }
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

    private func apply(_ update: MovementUpdate) {
        along = max(0, total - update.distanceRemaining)
        position.coordinate = update.coordinate.cl
        follow(update.coordinate, heading: update.bearing, animated: !firstFix)
        firstFix = false
        render(remaining: update.distanceRemaining)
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
        if let next = ahead.first {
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

        signCount.text = "\(ahead.count)"
        sign.accessibilityLabel = "\(ahead.count) cameras ahead"
        progressBar.setProgress(CGFloat(along / total))

        // Remaining time scales with the route's own estimate and the simulation speed.
        let seconds = option.durationSeconds * (remaining / total) / max(multiplier, 0.1)
        let arrival = Date().addingTimeInterval(seconds)
        arrivalLabel.text = arrival.formatted(date: .omitted, time: .shortened)
        metaLabel.text = [Format.duration(seconds), Format.distance(remaining),
                          Format.count(ahead.count, "camera"), Format.multiplier(multiplier)]
            .joined(separator: " · ")
        arrivalLabel.accessibilityLabel = "Arrival \(arrivalLabel.text ?? "")"
    }

    /// The camera alert scales in, holds, and leaves on its own. Speech and haptics come from
    /// ProximityAlertManager.
    private func showAlert(_ alert: ProximityAlertManager.Alert) {
        alertLabel.text = "Camera \(Format.distance(alert.distance)) ahead" +
            (alert.camera.facingText.map { " · faces \($0)" } ?? "")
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
            UIView.animate(withDuration: 0.3) { self.alertStrip.alpha = 0 }
        }
    }

    private func driveEnded(_ ending: RouteStreamer.Ending) {
        ended = true
        pauseButton.isEnabled = false
        speedButton.isEnabled = false
        switch ending {
        case .finished:
            bannerIcon.image = UIImage(systemName: "flag.checkered")
            bannerIcon.tintColor = .systemGreen
            bannerTitle.text = "Arrived"
            bannerDetail.text = "The simulated position is holding at the destination."
            render(remaining: 0)
        case .failed(let reason):
            // Say what failed instead of freezing the map.
            bannerIcon.image = UIImage(systemName: "exclamationmark.octagon.fill")
            bannerIcon.tintColor = Theme.danger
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
        if paused { model.session.pause() } else { model.session.resume() }
        pauseButton.configuration?.image = UIImage(systemName: paused ? "play.fill" : "pause.fill")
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
        let sheet = UIAlertController(title: "End \(mode.title.lowercased())?",
                                      message: "Ghosted stops simulating and your real location comes back.",
                                      preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "End \(mode.title)", style: .destructive) { [weak self] _ in self?.end() })
        sheet.addAction(UIAlertAction(title: "Keep going", style: .cancel))
        sheet.popoverPresentationController?.sourceView = endButton
        sheet.popoverPresentationController?.sourceRect = endButton.bounds
        present(sheet, animated: true)
    }

    private func end() {
        unbindSession()
        alertHideTask?.cancel()
        Task { [weak self] in
            guard let self else { return }
            // `stop()` clears the simulated position so every app sees real GPS again.
            await self.model.session.stop()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let finish = self.onFinish
            self.dismiss(animated: true) { finish?(true) }
        }
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        MapStyle.renderer(for: overlay, selectedTag: "drive")
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        MapStyle.view(for: annotation, on: mapView, selectedKind: nil)
    }
}
#endif
