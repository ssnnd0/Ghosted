// The Map tab's single bottom sheet, and the exposure bar it and Drive mode share. iOS-only.

#if os(iOS)
import UIKit
import GhostedCore

/// One sheet carries the whole Map-tab flow (docs/UI-DESIGN.md, "Fluid motion"): search, route
/// options and details are the same surface changing content and height.
///
/// A child view rather than a presented `UISheetPresentationController`: a presented sheet
/// covers the tab bar and blocks switching to Setup, which the two-tab structure needs.
@MainActor
final class BottomSheetView: UIView {
    enum Detent: Int, CaseIterable { case collapsed, medium, expanded }

    private(set) var detent: Detent = .collapsed
    var onDetentChange: ((Detent) -> Void)?

    private let panel = Theme.panel(cornerRadius: 22)
    private let grabber = UIView()
    private let grabArea = UIView()
    private let scroll = UIScrollView()
    private var content: UIView?
    private var heightConstraint: NSLayoutConstraint!
    private var panStartHeight: CGFloat = 0

    /// Height of the collapsed state. Set from the content so the search row always fits.
    var collapsedHeight: CGFloat = 150

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: -2)

        addSubview(panel)
        grabber.backgroundColor = .tertiaryLabel
        grabber.layer.cornerRadius = 2.5
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabArea.translatesAutoresizingMaskIntoConstraints = false
        grabArea.isAccessibilityElement = true
        grabArea.accessibilityLabel = "Sheet"
        grabArea.accessibilityHint = "Double-tap to change the sheet size"
        grabArea.accessibilityTraits = .button
        grabArea.addSubview(grabber)
        panel.contentView.addSubview(grabArea)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        scroll.showsVerticalScrollIndicator = false
        scroll.keyboardDismissMode = .interactive
        panel.contentView.addSubview(scroll)

        heightConstraint = heightAnchor.constraint(equalToConstant: collapsedHeight)
        NSLayoutConstraint.activate([
            heightConstraint,
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),

            grabArea.topAnchor.constraint(equalTo: panel.contentView.topAnchor),
            grabArea.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor),
            grabArea.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor),
            grabArea.heightAnchor.constraint(equalToConstant: 20),
            grabber.centerXAnchor.constraint(equalTo: grabArea.centerXAnchor),
            grabber.topAnchor.constraint(equalTo: grabArea.topAnchor, constant: 7),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            scroll.topAnchor.constraint(equalTo: grabArea.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor),
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleGrabberTap))
        grabArea.addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Replace the content: the old view fades out while the new one fades in and lifts ~24 pt.
    func setContent(_ view: UIView, detent: Detent? = nil) {
        let old = content
        content = view
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            view.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
        scroll.setContentOffset(.zero, animated: false)
        view.alpha = 0
        view.transform = CGAffineTransform(translationX: 0, y: 24)
        if let detent { move(to: detent) }
        Theme.animate({
            view.alpha = 1
            view.transform = .identity
            old?.alpha = 0
        }, completion: { _ in old?.removeFromSuperview() })
        UIAccessibility.post(notification: .layoutChanged, argument: view)
    }

    /// - Parameter velocity: the release speed of a drag in points per second (up is negative),
    ///   so the spring carries the gesture's momentum instead of starting from rest.
    func move(to detent: Detent, velocity: CGFloat = 0, haptic: Bool = false) {
        let changed = detent != self.detent
        let from = heightConstraint.constant
        self.detent = detent
        let target = height(for: detent)
        heightConstraint.constant = target
        let distance = target - from
        let normalised = abs(distance) > 1 ? min(max(-velocity / distance, -5), 5) : 0
        Theme.animate(velocity: normalised, { self.superview?.layoutIfNeeded() })
        if haptic && changed { Haptics.tick() }
        onDetentChange?(detent)
    }

    /// Re-apply the current detent, e.g. after rotation or when the collapsed height changes.
    func refreshHeight() {
        heightConstraint.constant = height(for: detent)
    }

    private var available: CGFloat {
        guard let superview else { return 600 }
        // The sheet sits 8 pt above the bottom safe area; keep its top 12 pt below the top one.
        let insets = superview.safeAreaInsets
        return superview.bounds.height - insets.top - insets.bottom - 8 - 12
    }

    private func height(for detent: Detent) -> CGFloat {
        switch detent {
        case .collapsed: return min(collapsedHeight, available)
        case .medium: return min(max(available * 0.48, collapsedHeight), available)
        case .expanded: return available
        }
    }

    @objc private func handleGrabberTap() {
        let next: Detent = detent == .expanded ? .collapsed : Detent(rawValue: detent.rawValue + 1) ?? .medium
        move(to: next, haptic: true)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        // Only the top strip and an unscrolled sheet drag the sheet; otherwise the scroll view
        // keeps its own gesture.
        let inScroll = scroll.contentOffset.y > 0 && pan.location(in: self).y > 44
        switch pan.state {
        case .began:
            panStartHeight = heightConstraint.constant
        case .changed:
            guard !inScroll else { return }
            let proposed = panStartHeight - pan.translation(in: self).y
            // Past either end the sheet resists, like a scroll view's rubber band.
            let low = collapsedHeight, high = available
            let resisted: CGFloat
            if proposed < low { resisted = low - (low - proposed) * 0.35 }
            else if proposed > high { resisted = high + (proposed - high) * 0.25 }
            else { resisted = proposed }
            heightConstraint.constant = max(collapsedHeight * 0.8, resisted)
            superview?.layoutIfNeeded()
        case .ended, .cancelled:
            let velocity = pan.velocity(in: self).y
            let projected = heightConstraint.constant - velocity * 0.2
            let nearest = Detent.allCases.min {
                abs(height(for: $0) - projected) < abs(height(for: $1) - projected)
            } ?? .medium
            move(to: nearest, velocity: velocity, haptic: true)
        default:
            break
        }
    }
}

/// A thin bar with amber camera ticks along a route, used in two places: the exposure chart
/// in Route details (horizontal) and the trip progress bar in Drive mode (vertical, as in the
/// Navigation SDK). Ticks before `progress` turn grey once passed.
@MainActor
final class ExposureBarView: UIView {
    enum Axis { case horizontal, vertical }

    private let axis: Axis
    private let track = UIView()
    private let fill = UIView()
    private var ticks: [UIView] = []
    private var fractions: [CGFloat] = []
    private var fillConstraint: NSLayoutConstraint?
    private(set) var progress: CGFloat = 0

    init(axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        track.backgroundColor = Theme.route.withAlphaComponent(0.25)
        track.layer.cornerRadius = 3
        track.translatesAutoresizingMaskIntoConstraints = false
        fill.backgroundColor = Theme.route
        fill.layer.cornerRadius = 3
        fill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(track)
        track.addSubview(fill)
        switch axis {
        case .horizontal:
            NSLayoutConstraint.activate([
                track.leadingAnchor.constraint(equalTo: leadingAnchor),
                track.trailingAnchor.constraint(equalTo: trailingAnchor),
                track.centerYAnchor.constraint(equalTo: centerYAnchor),
                track.heightAnchor.constraint(equalToConstant: 6),
                heightAnchor.constraint(equalToConstant: 22),
                fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                fill.topAnchor.constraint(equalTo: track.topAnchor),
                fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            ])
        case .vertical:
            // Bottom is where you are, top is the destination.
            NSLayoutConstraint.activate([
                track.topAnchor.constraint(equalTo: topAnchor),
                track.bottomAnchor.constraint(equalTo: bottomAnchor),
                track.centerXAnchor.constraint(equalTo: centerXAnchor),
                track.widthAnchor.constraint(equalToConstant: 6),
                widthAnchor.constraint(equalToConstant: 22),
                fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                fill.trailingAnchor.constraint(equalTo: track.trailingAnchor),
                fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            ])
        }
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// - Parameters:
    ///   - total: route length in metres.
    ///   - hits: cameras along the route.
    func configure(total: Double, hits: [CameraHit]) {
        ticks.forEach { $0.removeFromSuperview() }
        guard total > 0 else { ticks = []; fractions = []; return }
        fractions = hits.map { CGFloat(min(max($0.along / total, 0), 1)) }
        ticks = fractions.map { _ in
            let t = UIView()
            t.backgroundColor = Theme.camera
            t.layer.cornerRadius = 5
            t.layer.borderWidth = 2
            t.layer.borderColor = UIColor.systemBackground.cgColor
            addSubview(t)
            return t
        }
        accessibilityLabel = hits.isEmpty
            ? "No cameras along the route"
            : "\(Format.count(hits.count, "camera")) along the route"
        setNeedsLayout()
    }

    func setProgress(_ value: CGFloat) {
        progress = min(max(value, 0), 1)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let length = axis == .horizontal ? bounds.width : bounds.height
        if fillConstraint == nil {
            let c = axis == .horizontal
                ? fill.widthAnchor.constraint(equalToConstant: 0)
                : fill.heightAnchor.constraint(equalToConstant: 0)
            c.isActive = true
            fillConstraint = c
        }
        if fillConstraint?.constant != length * progress { fillConstraint?.constant = length * progress }
        for (tick, f) in zip(ticks, fractions) {
            let size: CGFloat = 10
            switch axis {
            case .horizontal:
                tick.frame = CGRect(x: f * length - size / 2, y: bounds.midY - size / 2, width: size, height: size)
            case .vertical:
                tick.frame = CGRect(x: bounds.midX - size / 2, y: (1 - f) * length - size / 2, width: size, height: size)
            }
            tick.backgroundColor = f < progress ? .systemGray : Theme.camera
        }
    }
}

/// A row with an SF Symbol, a title and an optional secondary line. Used for camera lists and
/// the explore sheet's shortcuts.
@MainActor
func infoRow(symbol: String, tint: UIColor, title: String, detail: String?) -> UIView {
    let icon = UIImageView(image: UIImage(systemName: symbol))
    icon.tintColor = tint
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
    NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 24)])

    let text = UIStackView()
    text.axis = .vertical
    text.spacing = 1
    text.addArrangedSubview(Theme.label(title, .footnote, .medium))
    if let detail {
        text.addArrangedSubview(Theme.label(detail, .caption1, color: .secondaryLabel))
    }
    let row = UIStackView(arrangedSubviews: [icon, text])
    row.spacing = 10
    row.alignment = .center
    row.isAccessibilityElement = true
    row.accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: ", ")
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    return row
}

@MainActor
func separator() -> UIView {
    let v = UIView()
    v.backgroundColor = .separator
    v.translatesAutoresizingMaskIntoConstraints = false
    v.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
    return v
}

@MainActor
func sectionHeader(_ text: String) -> UILabel {
    let l = Theme.label(text.uppercased(), .caption2, .semibold, color: .secondaryLabel)
    l.accessibilityTraits = .header
    return l
}
#endif
