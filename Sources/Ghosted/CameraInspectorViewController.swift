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

    init(camera: CameraNode, status: RouteStatus) {
        self.camera = camera
        self.status = status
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
        let badge = UIImageView(image: UIImage(systemName: "video.fill"))
        badge.tintColor = .white
        badge.backgroundColor = Theme.camera
        badge.contentMode = .center
        badge.layer.cornerRadius = 22
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 44),
            badge.heightAnchor.constraint(equalToConstant: 44),
        ])
        let title = Theme.label("License plate reader", .headline, .semibold)
        title.accessibilityTraits = .header
        let subtitle = Theme.label("Camera #\(camera.id)", .caption1, color: .secondaryLabel)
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

        // Actions. Share sends only what the user chooses to share; there is no account and no
        // report endpoint, so there is no Report button.
        let share = Theme.button("Share location", symbol: "square.and.arrow.up", kind: .tinted) { [weak self] in
            self?.share()
        }
        let copy = Theme.button("Copy", symbol: "doc.on.doc", kind: .plain) { [weak self] in
            guard let self else { return }
            UIPasteboard.general.string = Format.coordinate(self.camera.coordinate)
            Toast.show("Coordinates copied", in: self.view)
        }
        let actions = UIStackView(arrangedSubviews: [share, copy])
        actions.spacing = 8
        actions.distribution = .fillEqually
        stack.addArrangedSubview(actions)

        stack.addArrangedSubview(statusRow())
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(sectionHeader("Details"))
        stack.addArrangedSubview(infoRow(symbol: "mappin.and.ellipse", tint: .secondaryLabel,
                                         title: Format.coordinate(camera.coordinate), detail: "Location"))
        stack.addArrangedSubview(infoRow(symbol: "safari", tint: .secondaryLabel,
                                         title: camera.facingText ?? "Not recorded", detail: "Facing"))
        stack.addArrangedSubview(infoRow(symbol: "tray.full", tint: .secondaryLabel,
                                         title: "DeFlock / OpenStreetMap export",
                                         detail: "Source · imported on this iPhone"))
        stack.addArrangedSubview(Theme.label(
            "Camera data is crowdsourced and incomplete, and a mapped camera may have moved or been removed. " +
            "A route with no cameras shown may still pass unmapped ones.",
            .caption2, color: .secondaryLabel))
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
                           detail: "Passes \(Format.distance(passes)). No detour found that avoids it.")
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
