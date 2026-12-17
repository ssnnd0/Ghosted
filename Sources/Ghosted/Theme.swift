// Shared look for the Map, Drive and Setup screens (docs/UI-DESIGN.md, "Visual system"). iOS-only.

#if os(iOS)
import UIKit

/// Colours, type and small building blocks the screens share, so they cannot drift apart.
///
/// Type is one step smaller than the iOS default, as chosen in the design: Footnote (13 pt) for
/// body text and Caption (11–12 pt) for secondary text. Every font goes through `UIFontMetrics`,
/// so Dynamic Type still scales it.
@MainActor
enum Theme {

    // MARK: Colour

    /// Selected route and primary actions.
    static let route = UIColor.systemBlue
    /// The simulated position, wherever it appears: red, so it never reads as the real you.
    static let simulated = UIColor.systemRed
    /// The phone's real position.
    static let realPosition = UIColor.systemBlue
    /// Alternative routes on the map.
    static let routeAlternative = UIColor.systemGray
    /// Cameras and proximity alerts, and nothing else.
    static let camera = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.00, green: 0.71, blue: 0.20, alpha: 1)
            : UIColor(red: 0.86, green: 0.52, blue: 0.00, alpha: 1)
    }
    /// End Drive and errors only, so red keeps its meaning.
    static let danger = UIColor.systemRed
    /// The large travel time, as in Google Maps.
    static let time = UIColor.systemGreen

    // MARK: Type

    /// A text-style font at a chosen weight that still follows Dynamic Type.
    /// Base size at the default (Large) text size. `UIFontMetrics` then applies the user's
    /// setting once; reading `preferredFont` here would scale twice.
    private static func baseSize(_ style: UIFont.TextStyle) -> CGFloat {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        return UIFont.preferredFont(forTextStyle: style, compatibleWith: large).pointSize
    }

    static func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont {
        let base = baseSize(style)
        return UIFontMetrics(forTextStyle: style)
            .scaledFont(for: .systemFont(ofSize: base, weight: weight))
    }

    /// Tabular digits for times, distances and counts, so numbers do not jitter as they change.
    static func digits(_ style: UIFont.TextStyle, _ weight: UIFont.Weight = .regular) -> UIFont {
        let base = baseSize(style)
        return UIFontMetrics(forTextStyle: style)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: base, weight: weight))
    }

    static func label(_ text: String? = nil,
                      _ style: UIFont.TextStyle = .footnote,
                      _ weight: UIFont.Weight = .regular,
                      color: UIColor = .label,
                      lines: Int = 0) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = font(style, weight)
        l.textColor = color
        l.numberOfLines = lines
        l.adjustsFontForContentSizeCategory = true
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    // MARK: Buttons

    enum ButtonKind { case primary, tinted, plain, destructive }

    /// Capsule buttons for the sheet and the drive bar. 44 pt minimum height.
    static func button(_ title: String?, symbol: String? = nil, kind: ButtonKind,
                       action: @escaping @MainActor () -> Void) -> UIButton {
        var config: UIButton.Configuration
        switch kind {
        case .primary:
            config = .filled()
            config.baseBackgroundColor = route
            config.baseForegroundColor = .white
        case .tinted:
            config = .tinted()
            config.baseForegroundColor = route
            config.baseBackgroundColor = route
        case .plain:
            config = .gray()
            config.baseForegroundColor = .label
        case .destructive:
            config = .filled()
            config.baseBackgroundColor = danger
            config.baseForegroundColor = .white
        }
        config.cornerStyle = .capsule
        config.title = title
        if let symbol {
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 6
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        }
        config.buttonSize = .medium
        let button = PressableButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    /// Round floating map control: 44 pt, blurred, with an SF Symbol and a VoiceOver label.
    static func roundButton(symbol: String, label: String,
                            action: @escaping @MainActor () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = .label
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        let button = PressableButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    // MARK: Material

    /// A blurred panel with continuous corners. Solid when Reduce Transparency is on.
    static func panel(cornerRadius: CGFloat) -> UIVisualEffectView {
        let effect: UIVisualEffect? = UIAccessibility.isReduceTransparencyEnabled
            ? nil
            : UIBlurEffect(style: .systemThinMaterial)
        let v = UIVisualEffectView(effect: effect)
        if effect == nil { v.backgroundColor = .secondarySystemBackground }
        v.layer.cornerRadius = cornerRadius
        v.layer.cornerCurve = .continuous
        v.clipsToBounds = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    /// Replace a label's text with a short cross-dissolve, so changing numbers and messages do
    /// not pop. No animation when the text is unchanged or Reduce Motion is on.
    static func setText(_ label: UILabel, _ text: String?) {
        guard label.text != text else { return }
        if UIAccessibility.isReduceMotionEnabled || label.window == nil {
            label.text = text
            return
        }
        UIView.transition(with: label, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { label.text = text }, completion: nil)
    }

    /// Run `changes` inside a cross-dissolve of `view` (icon swaps, rebuilt button stacks).
    static func crossfade(_ view: UIView, duration: TimeInterval = 0.2,
                          _ changes: @escaping @MainActor () -> Void) {
        if UIAccessibility.isReduceMotionEnabled || view.window == nil {
            changes()
            return
        }
        UIView.transition(with: view, duration: duration, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { changes() }, completion: nil)
    }

    /// Spring used for sheets, banners and cards. A short cross-fade under Reduce Motion.
    /// `velocity` carries a gesture's speed (fraction of the distance per second) into the spring.
    static func animate(velocity: CGFloat = 0,
                        _ changes: @escaping @MainActor () -> Void,
                        completion: (@MainActor (Bool) -> Void)? = nil) {
        // Closure literals rather than passing `changes` through, so they pick up whatever
        // isolation the SDK declares for these parameters.
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction],
                           animations: { changes() }, completion: { done in completion?(done) })
        } else {
            UIView.animate(springDuration: 0.45, bounce: 0.18, initialSpringVelocity: velocity, delay: 0,
                           options: [.allowUserInteraction],
                           animations: { changes() }, completion: { done in completion?(done) })
        }
    }
}

/// The app's haptics, in one place so they stay rare and consistent: a light tap for starting
/// and ending, a tick when a sheet snaps to a new height, success and warning for outcomes.
@MainActor
enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func commit() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func tick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

/// Scales to 0.96 while pressed, the press state the design asks for.
final class PressableButton: UIButton {
    override var isHighlighted: Bool {
        didSet {
            let scale: CGFloat = isHighlighted ? 0.96 : 1
            UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState],
                           animations: { self.transform = CGAffineTransform(scaleX: scale, y: scale) },
                           completion: nil)
        }
    }
}

/// A short, self-dismissing message at the top of the screen, e.g. "Real location restored".
@MainActor
enum Toast {
    private static weak var current: UIView?

    /// One toast at a time: a new one replaces the old, which fades out.
    static func show(_ text: String, symbol: String = "checkmark.circle.fill",
                     tint: UIColor = .systemGreen, in host: UIView) {
        if let old = current {
            UIView.animate(withDuration: 0.15, animations: { old.alpha = 0 }, completion: { _ in old.removeFromSuperview() })
        }
        let panel = Theme.panel(cornerRadius: 20)
        panel.isAccessibilityElement = true
        panel.accessibilityLabel = text
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = tint
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = Theme.label(text, .footnote, .semibold)
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(row)
        host.addSubview(panel)
        current = panel
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),
            panel.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: host.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            panel.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 8),
        ])
        UIAccessibility.post(notification: .announcement, argument: text)
        panel.alpha = 0
        panel.transform = CGAffineTransform(translationX: 0, y: -24)
        Theme.animate({
            panel.alpha = 1
            panel.transform = .identity
        })
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            guard current === panel else { return }
            Theme.animate({
                panel.alpha = 0
                panel.transform = CGAffineTransform(translationX: 0, y: -16)
            }, completion: { _ in panel.removeFromSuperview() })
        }
    }
}
#endif
