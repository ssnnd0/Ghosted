// Camera inspector: the sheet that opens from a camera pin. iOS-only.
// Design: docs/UI-DESIGN.md, screen 6.

#if os(iOS)
import UIKit
import GhostedCore

@MainActor
final class CameraInspectorViewController: UIViewController {

    enum RouteStatus {
        case noRoute
        case notOnRoute
        case onRoute(passes: Double, kind: RouteOptionKind)
        case avoided(kind: RouteOptionKind)
    }

    private let camera: CameraNode
    private let status: RouteStatus

    private let reported: ReportedCamera?
    private weak var scrollStack: UIStackView?
    private let onRemoveReport: (@MainActor (Int64) -> Void)?

    init(camera: CameraNode, status: RouteStatus, reported: ReportedCamera? = nil,
         onRemoveReport: (@MainActor (Int64) -> Void)? = nil) {
        self.camera = camera
        self.status = status
        self.reported = reported
        self.onRemoveReport = onRemoveReport
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        scrollStack = stack
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])

        // Header: amber badge, type, close.
        let badge = UIImageView(image: UIImage(systemName: camera.kind.symbol))
        badge.tintColor = .white
        badge.backgroundColor = camera.kind.tint
        badge.contentMode = .center
        badge.layer.cornerRadius = 22
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 44),
            badge.heightAnchor.constraint(equalToConstant: 44),
        ])
        let title = Theme.label(camera.kind == .alpr ? "License plate reader" : camera.kind.title, .headline, .semibold)
        title.accessibilityTraits = .header
        let subtitle = Theme.label(reported == nil ? "Camera #\(camera.id)" : "Reported by you",
                                   .caption1, color: .secondaryLabel)
        let titles = UIStackView(arrangedSubviews: [title, subtitle])
        titles.axis = .vertical
        titles.spacing = 2
        let close = Theme.roundButton(symbol: "xmark.circle.fill", label: "Close") { [weak self] in
            self?.dismiss(animated: true)
        }
        close.tintColor = .secondaryLabel
        let header = UIStackView(arrangedSubviews: [badge, titles, close])
        header.spacing = 12
        header.alignment = .center
        stack.addArrangedSubview(header)

        // Actions. Share sends only what the user chooses to share. Reports stay on this iPhone.
        let share = Theme.button("Share location", symbol: "square.and.arrow.up", kind: .tinted) { [weak self] in
            self?.share()
        }
        let copy = Theme.button("Copy", symbol: "doc.on.doc", kind: .plain) { [weak self] in
            guard let self else { return }
            UIPasteboard.general.string = Format.coordinate(self.camera.coordinate)
            Haptics.tap()
            Toast.show("Coordinates copied", symbol: "doc.on.doc", in: self.view)
        }
        let actions = UIStackView(arrangedSubviews: [share, copy])
        actions.spacing = 8
        actions.distribution = .fillEqually
        stack.addArrangedSubview(actions)

        if let reported, let onRemoveReport {
            let remove = Theme.button("Remove my report", symbol: "trash", kind: .destructive) { [weak self] in
                onRemoveReport(reported.id)
                self?.dismiss(animated: true)
            }
            stack.addArrangedSubview(remove)
        }
        stack.addArrangedSubview(statusCard())
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(sectionHeader("Details"))
        stack.addArrangedSubview(infoRow(symbol: "mappin.and.ellipse", tint: .secondaryLabel,
                                         title: Format.coordinate(camera.coordinate), detail: "Location"))
        stack.addArrangedSubview(infoRow(symbol: "safari", tint: .secondaryLabel,
                                         title: camera.facingText ?? "Not recorded", detail: "Facing"))
        stack.addArrangedSubview(infoRow(symbol: "tray.full", tint: .secondaryLabel,
                                         title: reported == nil ? "OpenStreetMap / DeFlock" : "Your report",
                                         detail: reported == nil ? "Source · imported on this iPhone"
                                             : (reported?.note.isEmpty == false ? reported?.note : "Source · reported on this iPhone")))
        stack.addArrangedSubview(Theme.label(
            "Camera data is crowdsourced and incomplete, and a mapped camera may have moved or been removed. " +
            "A route with no cameras shown may still pass unmapped ones.",
            .caption2, color: .secondaryLabel))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !UIAccessibility.isReduceMotionEnabled, let stack = scrollStack else { return }
        // Sections rise in one after another, a few points apart, instead of appearing at once.
        for (i, section) in stack.arrangedSubviews.enumerated() {
            section.alpha = 0
            section.transform = CGAffineTransform(translationX: 0, y: 14)
            UIView.animate(springDuration: 0.45, bounce: 0.1, initialSpringVelocity: 0, delay: 0.04 * Double(i),
                           options: [.allowUserInteraction], animations: {
                section.alpha = 1
                section.transform = .identity
            }, completion: nil)
        }
    }

    /// The on-route state as a tinted card: amber when the route passes the camera, green when
    /// it does not, so the answer reads before the words do.
    private func statusCard() -> UIView {
        let row = statusRow()
        let tint: UIColor
        switch status {
        case .onRoute: tint = Theme.camera
        case .notOnRoute, .avoided: tint = .systemGreen
        case .noRoute: tint = .secondaryLabel
        }
        let card = UIView()
        card.backgroundColor = tint.withAlphaComponent(0.12)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        return card
    }

    private func statusRow() -> UIView {
        switch status {
        case .noRoute:
            return infoRow(symbol: "map", tint: .secondaryLabel, title: "No route planned",
                           detail: "Plan a route to see whether it passes this camera.")
        case .notOnRoute:
            return infoRow(symbol: "checkmark.shield", tint: .systemGreen, title: "Not on any route option",
                           detail: nil)
        case .onRoute(let passes, let kind):
            return infoRow(symbol: "video.fill", tint: Theme.camera,
                           title: "On the \(kind.title) route",
                           detail: "Passes \(Format.distance(passes)) on this route.")
        case .avoided(let kind):
            return infoRow(symbol: "video.slash", tint: .systemGreen,
                           title: "Avoided by the \(kind.title) route",
                           detail: "Another option passes it.")
        }
    }

    private func share() {
        let text = "ALPR camera at \(Format.coordinate(camera.coordinate))"
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = view
        present(controller, animated: true)
    }
}
#endif
