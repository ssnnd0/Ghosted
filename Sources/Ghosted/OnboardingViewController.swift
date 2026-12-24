// First-launch setup walkthrough. iOS only.
//
// Five steps (OnboardingStep in GhostedCore): welcome, pairing file, WireGuard, background running,
// connect. Developer Mode is a system setting and the disk image downloads by itself, so neither is a step.
// Each shows what to do and, where the app can do it, a
// button for it. Every step can be skipped, and Settings can run the walkthrough again.

#if os(iOS)
import UIKit
import GhostedCore

@MainActor
final class OnboardingViewController: UIViewController {
    private let model: AppModel
    private var step: OnboardingStep = .welcome
    private let content = UIStackView()
    private let scroll = UIScrollView()
    private let progressLabel = Theme.label("", .caption1, .semibold, color: .secondaryLabel, lines: 1)
    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let bottomBar = UIStackView()
    private var tunnelStatusLabel: UILabel?
    private var poll: Task<Void, Never>?
    /// Top-right slot: "Skip setup" until the VPN connects, then a green "Connected" button.
    private let skipSlot = UIView()
    private var skipButton: UIButton?
    private var showsConnected = false
    private var announcedConnected = false
    private lazy var actions: SetupFlowActions = {
        let a = SetupFlowActions(presenter: self, model: model)
        a.onChange = { [weak self] in self?.render() }
        return a
    }()

    /// Called when the walkthrough ends, finished or skipped.
    var onFinish: (@MainActor () -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        progressLabel.translatesAutoresizingMaskIntoConstraints = false
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.progressTintColor = Theme.route

        let skip = skipSlot
        skip.translatesAutoresizingMaskIntoConstraints = false
        setSkipButton(connected: false, animated: false)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        bottomBar.axis = .horizontal
        bottomBar.spacing = 12
        bottomBar.distribution = .fillEqually
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(progressLabel)
        view.addSubview(skip)
        view.addSubview(progressBar)
        view.addSubview(scroll)
        view.addSubview(bottomBar)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            progressLabel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 14),
            progressLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            skip.centerYAnchor.constraint(equalTo: progressLabel.centerYAnchor),
            skip.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            progressBar.topAnchor.constraint(equalTo: progressLabel.bottomAnchor, constant: 10),
            progressBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            bottomBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            bottomBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            bottomBar.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
        ])

        model.observePhase(self) { [weak self] _ in self?.render() }
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The disk image needs no help from the user, so fetch it quietly from the first screen on.
        if !actions.diskImageMissing.isEmpty { actions.downloadDiskImage() }
        // The WireGuard handshake happens in another app, so keep the status line current.
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tunnelStatusLabel?.text = self.model.session.tunnelStatus
                self.syncConnectedButton()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        poll?.cancel()
        poll = nil
    }

    // MARK: Connected button

    /// Swaps the top-right button between "Skip setup" and "Connected" with a short cross-fade.
    private func setSkipButton(connected: Bool, animated: Bool) {
        let button: UIButton
        if connected {
            button = Theme.button("Connected", symbol: "checkmark.circle.fill", kind: .primary) { [weak self] in
                self?.showConnectedModal()
            }
            button.configuration?.baseBackgroundColor = .systemGreen
            button.accessibilityLabel = "VPN connected. Tap for details."
        } else {
            button = Theme.button("Skip setup", kind: .plain) { [weak self] in self?.finish() }
        }
        let old = skipButton
        skipButton = button
        showsConnected = connected
        skipSlot.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: skipSlot.topAnchor),
            button.bottomAnchor.constraint(equalTo: skipSlot.bottomAnchor),
            button.leadingAnchor.constraint(equalTo: skipSlot.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: skipSlot.trailingAnchor),
        ])
        guard animated, let old else {
            old?.removeFromSuperview()
            return
        }
        button.alpha = 0
        UIView.animate(withDuration: 0.3, animations: {
            button.alpha = 1
            old.alpha = 0
        }, completion: { _ in
            old.removeFromSuperview()
        })
    }

    /// Keeps the top-right button in step with the tunnel, and announces the first connection once.
    private func syncConnectedButton() {
        let up = model.session.tunnelIsUp
        if up != showsConnected { setSkipButton(connected: up, animated: true) }
        if up, !announcedConnected {
            announcedConnected = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showConnectedModal()
        }
        if !up { announcedConnected = false }
    }

    private func showConnectedModal() {
        guard presentedViewController == nil else { return }
        let onWireGuardStep = step == .wireGuard
        Modal.confirm(
            from: self, symbol: "checkmark.shield.fill", tint: .systemGreen,
            title: "VPN connected",
            message: "WireGuard is talking to \(AppName.current). Nothing else to do on this step.",
            actions: [
                Modal.Action(title: onWireGuardStep ? "Continue" : "Done", style: .primary) { [weak self] in
                    if onWireGuardStep { self?.advance() }
                },
                Modal.Action(title: "Stay here", style: .cancel) {},
            ])
    }

    // MARK: Navigation

    private func go(to newStep: OnboardingStep) {
        if step == .wireGuard && newStep != .wireGuard { model.session.releaseTunnelHold() }
        let forward = newStep.position >= step.position
        step = newStep
        if step == .wireGuard { holdForTunnel() }
        render()
        scroll.setContentOffset(.zero, animated: false)
        // The new step slides in from the side it is on, like a page turn; a fade under Reduce Motion.
        Haptics.tick()
        content.alpha = 0
        content.transform = UIAccessibility.isReduceMotionEnabled
            ? .identity : CGAffineTransform(translationX: forward ? 32 : -32, y: 0)
        Theme.animate({
            self.content.alpha = 1
            self.content.transform = .identity
        })
        UIAccessibility.post(notification: .screenChanged, argument: content)
    }

    private func advance() {
        if let next = step.next { go(to: next) } else { finish() }
    }

    private func finish() {
        OnboardingProgress.markCompleted()
        model.session.releaseTunnelHold()
        dismiss(animated: true)
        onFinish?()
    }

    /// Keeps Ghosted alive while the user visits the WireGuard app.
    private func holdForTunnel() {
        do {
            try model.session.holdForTunnelSetup()
        } catch {
            Modal.error(from: self, title: "Couldn't keep \(AppName.current) running",
                        message: "iOS refused background audio: \(error.localizedDescription). " +
                                 "Keep \(AppName.current) on screen while you set up WireGuard.")
        }
    }

    // MARK: Rendering

    private func render() {
        progressLabel.text = "Step \(step.position) of \(OnboardingStep.count)"
        progressBar.setProgress(Float(step.position) / Float(OnboardingStep.count), animated: true)
        tunnelStatusLabel = nil
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let icon = UIImageView(image: Tile.image(step.symbol, Theme.route, size: 64))
        icon.contentMode = .center
        content.addArrangedSubview(icon)
        let title = Theme.label(step.title, .title2, .bold)
        title.textAlignment = .center
        title.accessibilityTraits = .header
        content.addArrangedSubview(title)
        let summary = Theme.label(step.summary, .footnote, color: .secondaryLabel)
        summary.textAlignment = .center
        content.addArrangedSubview(summary)

        for (index, line) in step.instructions.enumerated() {
            content.addArrangedSubview(instructionRow(index: step == .background ? nil : index + 1, text: line))
        }

        addStepControls()
        configureBottomBar()
    }

    private func instructionRow(index: Int?, text: String) -> UIView {
        let marker = Theme.label(index.map(String.init) ?? "•", .footnote, .bold, color: Theme.route, lines: 1)
        marker.widthAnchor.constraint(equalToConstant: 18).isActive = true
        marker.textAlignment = .center
        let body = Theme.label(text, .footnote)
        let row = UIStackView(arrangedSubviews: [marker, body])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    private func status(_ text: String, good: Bool) -> UILabel {
        let label = Theme.label((good ? "✓ " : "") + text, .footnote, .semibold, color: good ? .systemGreen : .secondaryLabel)
        label.textAlignment = .center
        return label
    }

    private func addStepControls() {
        switch step {
        case .welcome:
            break

        case .pairingFile:
            let saved = actions.pairingSaved
            let folder = actions.pairingFolderName
            content.addArrangedSubview(status(saved ? "Pairing file saved on this iPhone"
                                                    : (folder.map { "Watching “\($0)”. No pairing file in it yet" } ?? "No folder chosen yet"),
                                              good: saved))
            content.addArrangedSubview(Theme.button(folder == nil ? "Choose pairing folder…" : "Choose a different folder…",
                                                    symbol: "folder.fill", kind: saved ? .tinted : .primary) { [weak self] in
                self?.actions.pickPairingFolder()
            })
            content.addArrangedSubview(Theme.button(actions.isPairingOnDevice ? "Cancel pairing" : "Pair on this iPhone, no computer (iOS 27)…",
                                                    symbol: "iphone.gen3", kind: .tinted) { [weak self] in
                guard let self else { return }
                if self.actions.isPairingOnDevice { self.actions.cancelPairingOnThisPhone() } else { self.actions.pairOnThisPhone() }
            })
            if let pairing = actions.onDevicePairingStatus {
                content.addArrangedSubview(status(pairing, good: pairing.hasPrefix("Paired")))
            }

        case .wireGuard:
            content.addArrangedSubview(Theme.button("Get WireGuard from the App Store", symbol: "arrow.down.app.fill",
                                                    kind: .tinted) { [weak self] in
                self?.actions.openWireGuardInAppStore()
            })
            content.addArrangedSubview(Theme.button("Share config to WireGuard", symbol: "square.and.arrow.up",
                                                    kind: .primary) { [weak self] in
                self?.actions.shareWireGuardConfig()
            })
            let tunnel = status(model.session.tunnelStatus, good: model.session.tunnelIsUp)
            tunnelStatusLabel = tunnel
            content.addArrangedSubview(tunnel)
            content.addArrangedSubview(status(model.session.isKeepAliveArmed
                                              ? "\(AppName.current) will keep running while you switch apps"
                                              : "\(AppName.current) is not holding background running yet",
                                              good: model.session.isKeepAliveArmed))

        case .background:
            let armed = model.session.isKeepAliveArmed
            content.addArrangedSubview(status(armed ? "Background running is on" : "Background running is off", good: armed))
            content.addArrangedSubview(Theme.button(armed ? "Background running is on" : "Turn on background running",
                                                    symbol: "moon.zzz.fill", kind: armed ? .tinted : .primary) { [weak self] in
                guard let self else { return }
                do {
                    try self.model.session.holdForTunnelSetup()
                } catch {
                    Modal.error(from: self, title: "Couldn't turn on background running", message: error.localizedDescription)
                }
                self.render()
            })
            content.addArrangedSubview(Theme.label("iOS will ask for location access. Choose Always so \(AppName.current) can keep " +
                                                   "running. The background keep-alive ignores the location updates it receives.",
                                                   .caption1, color: .secondaryLabel))

        case .connect:
            let checks = RuntimeContractAudit.checklist(overrides: model.contractOverrides)
            for check in checks {
                let done = check.status == .ready
                var text = check.title + (done ? "" : " · pending")
                if check.id == "ddi-mount", !done, let note = actions.diskImageStatus { text = check.title + " · " + note }
                content.addArrangedSubview(status(text, good: done))
            }
            switch model.session.phase {
            case .starting:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                content.addArrangedSubview(spinner)
                let session = model.session
                content.addArrangedSubview(Theme.label(
                    "Trying every second (attempt \(session.connectAttempt))."
                        + (session.lastAttemptError.map { " Last failure: \(ErrorSummary.short($0))" } ?? ""),
                    .footnote, color: session.lastAttemptError == nil ? .secondaryLabel : Theme.danger))
                if let raw = session.lastAttemptError, ErrorSummary.isTruncated(raw) { addCopyDetails(raw) }
                content.addArrangedSubview(Theme.button("Stop trying", symbol: "xmark.circle", kind: .tinted) { [weak self] in
                    self?.model.session.cancelConnecting()
                })
            case .failed(let why):
                content.addArrangedSubview(Theme.label("Couldn't connect. \(ErrorSummary.short(why))", .footnote, color: Theme.danger))
                if ErrorSummary.isTruncated(why) { addCopyDetails(why) }
            case .ready:
                content.addArrangedSubview(Theme.label("Connected. \(AppName.current) is ready; you can leave the app and it keeps running.",
                                                       .footnote, .semibold, color: .systemGreen))
            case .idle:
                break
            }
            if model.session.canStart {
                content.addArrangedSubview(Theme.button("Connect", symbol: "bolt.horizontal.circle", kind: .primary) { [weak self] in
                    guard let self else { return }
                    Task { await self.model.session.start() }
                })
            }

        @unknown default:
            break
        }
    }

    /// A long raw error stays off the screen; this copies the whole text for a bug report.
    private func addCopyDetails(_ raw: String) {
        content.addArrangedSubview(Theme.button("Copy full error", symbol: "doc.on.doc", kind: .plain) { [weak self] in
            UIPasteboard.general.string = raw
            Haptics.tap()
            if let view = self?.view { Toast.show("Copied", symbol: "doc.on.doc", in: view) }
        })
    }

    private func configureBottomBar() {
        bottomBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let previous = step.previous {
            bottomBar.addArrangedSubview(Theme.button("Back", kind: .plain) { [weak self] in self?.go(to: previous) })
        }
        let title: String
        switch step {
        case .welcome: title = "Start"
        case .pairingFile: title = actions.pairingSaved ? "Continue" : "Skip for now"
        case .wireGuard: title = model.session.tunnelIsUp ? "Continue" : "Skip for now"
        case .background: title = "Continue"
        case .connect: title = model.session.phase == .ready ? "Finish" : "Finish later"
        @unknown default: title = "Continue"
        }
        bottomBar.addArrangedSubview(Theme.button(title, kind: .primary) { [weak self] in self?.advance() })
    }
}
#endif
