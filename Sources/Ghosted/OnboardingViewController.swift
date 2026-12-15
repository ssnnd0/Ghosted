// First-launch setup walkthrough. iOS only.
//
// Seven steps (OnboardingStep in GhostedCore): welcome, Developer Mode, pairing file, disk image,
// WireGuard, background running, connect. Each shows what to do and, where the app can do it, a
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

        let skip = Theme.button("Skip setup", kind: .plain) { [weak self] in self?.finish() }
        skip.translatesAutoresizingMaskIntoConstraints = false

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
        // The WireGuard handshake happens in another app, so keep the status line current.
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tunnelStatusLabel?.text = self.model.session.tunnelStatus
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        poll?.cancel()
        poll = nil
    }

    // MARK: Navigation

    private func go(to newStep: OnboardingStep) {
        if step == .wireGuard && newStep != .wireGuard { model.session.releaseTunnelHold() }
        step = newStep
        if step == .diskImage, !actions.diskImageMissing.isEmpty { actions.downloadDiskImage() }
        if step == .wireGuard { holdForTunnel() }
        render()
        scroll.setContentOffset(.zero, animated: false)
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
            let alert = UIAlertController(title: "Couldn't keep Ghosted running",
                                          message: "iOS refused background audio: \(error.localizedDescription). " +
                                                   "Keep Ghosted on screen while you set up WireGuard.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    // MARK: Rendering

    private func render() {
        progressLabel.text = "Step \(step.position) of \(OnboardingStep.count)"
        progressBar.progress = Float(step.position) / Float(OnboardingStep.count)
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
        case .welcome, .developerMode:
            break

        case .pairingFile:
            let saved = actions.pairingSaved
            content.addArrangedSubview(status(saved ? "Pairing file saved on this iPhone" : "Not added yet", good: saved))
            content.addArrangedSubview(Theme.button(saved ? "Choose a different file…" : "Choose pairing file…",
                                                    symbol: "key.fill", kind: saved ? .tinted : .primary) { [weak self] in
                self?.actions.pickPairingFile()
            })

        case .diskImage:
            let missing = actions.diskImageMissing
            content.addArrangedSubview(status(missing.isEmpty ? "All 3 files are on this iPhone"
                                                              : "\(3 - missing.count) of 3 files added",
                                              good: missing.isEmpty))
            if let progress = actions.diskImageProgress {
                let bar = UIProgressView(progressViewStyle: .default)
                bar.progress = Float(progress)
                bar.progressTintColor = Theme.route
                content.addArrangedSubview(bar)
                content.addArrangedSubview(Theme.label(actions.diskImageStatus ?? "Downloading…", .caption1,
                                                       color: .secondaryLabel))
            } else if !missing.isEmpty {
                content.addArrangedSubview(Theme.button("Download automatically (about 17 MB)", symbol: "arrow.down.circle.fill",
                                                        kind: .primary) { [weak self] in
                    self?.actions.downloadDiskImage()
                })
            }
            content.addArrangedSubview(Theme.button(missing.isEmpty ? "Choose a different folder…" : "Or choose a folder yourself…",
                                                    symbol: "externaldrive.fill", kind: .tinted) { [weak self] in
                self?.actions.pickDiskImage()
            })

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
                                              ? "Ghosted will keep running while you switch apps"
                                              : "Ghosted is not holding background running yet",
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
                    let alert = UIAlertController(title: "Couldn't turn on background running",
                                                  message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
                self.render()
            })
            content.addArrangedSubview(Theme.label("iOS will ask for location access. Choose Always so Ghosted can keep " +
                                                   "running. The background keep-alive ignores the location updates it receives.",
                                                   .caption1, color: .secondaryLabel))

        case .connect:
            let checks = RuntimeContractAudit.checklist(overrides: model.contractOverrides)
            for check in checks {
                let done = check.status == .ready
                content.addArrangedSubview(status(check.title + (done ? "" : " · pending"), good: done))
            }
            switch model.session.phase {
            case .starting:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                content.addArrangedSubview(spinner)
            case .failed(let why):
                content.addArrangedSubview(Theme.label("Last try failed: \(why)", .footnote, color: Theme.danger))
            case .ready:
                content.addArrangedSubview(Theme.label("Connected. Ghosted is ready; you can leave the app and it keeps running.",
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

    private func configureBottomBar() {
        bottomBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let previous = step.previous {
            bottomBar.addArrangedSubview(Theme.button("Back", kind: .plain) { [weak self] in self?.go(to: previous) })
        }
        let title: String
        switch step {
        case .welcome: title = "Start"
        case .developerMode: title = "I turned it on"
        case .pairingFile: title = actions.pairingSaved ? "Continue" : "Skip for now"
        case .diskImage: title = actions.diskImageMissing.isEmpty ? "Continue" : "Skip for now"
        case .wireGuard: title = model.session.tunnelIsUp ? "Continue" : "Skip for now"
        case .background: title = "Continue"
        case .connect: title = model.session.phase == .ready ? "Finish" : "Finish later"
        @unknown default: title = "Continue"
        }
        bottomBar.addArrangedSubview(Theme.button(title, kind: .primary) { [weak self] in self?.advance() })
    }
}
#endif
