// The on-map joystick: a thumb pad plus a travel-speed picker. It owns the 1 Hz stepping loop
// and hands each new position to the session; the map controller only shows and hides it.
// iOS-only.

#if os(iOS)
import GhostedCore
import UIKit

/// A round pad with a knob that follows the thumb and springs back to the centre.
@MainActor
final class JoystickPad: UIView {
    static let size: CGFloat = 148
    private let knob = UIView()
    private let ring = UIView()
    private var knobX: NSLayoutConstraint!
    private var knobY: NSLayoutConstraint!

    /// Bearing in degrees clockwise from north, and deflection 0...1. Called while the thumb
    /// moves and once more with deflection 0 when it lifts.
    var onChange: (@MainActor (_ bearing: Double, _ deflection: Double) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        ring.backgroundColor = UIColor.secondarySystemBackground
        ring.layer.cornerRadius = Self.size / 2
        ring.layer.borderWidth = 1
        ring.layer.borderColor = UIColor.separator.cgColor
        ring.isUserInteractionEnabled = false
        ring.translatesAutoresizingMaskIntoConstraints = false
        knob.backgroundColor = Theme.simulated
        knob.layer.cornerRadius = 28
        knob.isUserInteractionEnabled = false
        knob.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ring)
        addSubview(knob)
        knobX = knob.centerXAnchor.constraint(equalTo: centerXAnchor)
        knobY = knob.centerYAnchor.constraint(equalTo: centerYAnchor)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
            ring.topAnchor.constraint(equalTo: topAnchor),
            ring.bottomAnchor.constraint(equalTo: bottomAnchor),
            ring.leadingAnchor.constraint(equalTo: leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: trailingAnchor),
            knob.widthAnchor.constraint(equalToConstant: 56),
            knob.heightAnchor.constraint(equalToConstant: 56),
            knobX, knobY,
        ])
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
        isAccessibilityElement = true
        accessibilityLabel = "Joystick"
        accessibilityHint = "Drag to move the simulated position. Direction and distance set bearing and speed."
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            let p = pan.location(in: self)
            let radius = Double(Self.size / 2 - 28)
            let dx = Double(p.x - Self.size / 2), dy = Double(p.y - Self.size / 2)
            // Keep the knob inside the ring even when the thumb strays past it.
            let distance = (dx * dx + dy * dy).squareRoot()
            let scale = distance > radius && distance > 0 ? radius / distance : 1
            knobX.constant = CGFloat(dx * scale)
            knobY.constant = CGFloat(dy * scale)
            if let r = Joystick.reading(dx: dx, dy: dy, radius: radius) {
                onChange?(r.bearing, r.deflection)
            }
        default:
            knobX.constant = 0
            knobY.constant = 0
            onChange?(0, 0)
        }
    }
}

/// The pad, the travel-mode picker and a Done button, drawn as one bottom panel.
@MainActor
final class JoystickOverlay: UIView {
    private let panel = Theme.panel(cornerRadius: 28)
    private let pad = JoystickPad(frame: .zero)
    private let speedLabel = Theme.label("0.0 m/s", .title3, .semibold, color: .label, lines: 1)
    private let detailLabel = Theme.label("Drag the pad to move", .caption1, .regular,
                                          color: .secondaryLabel, lines: 2)
    private var stick: Joystick
    private let modes: [TravelMode] = [.walking, .running, .cycling, .driving]
    private var loop: Task<Void, Never>?
    private var failures = 0

    private let session: SpoofingSession
    /// Called after every accepted step, so the map can follow the position.
    var onMoved: (@MainActor (Coordinate) -> Void)?
    /// Called when the user taps Done, or the service is lost.
    var onFinished: (@MainActor (_ message: String?) -> Void)?

    init(session: SpoofingSession, start: Coordinate) {
        self.session = session
        self.stick = Joystick(start: start, mode: .walking)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        let picker = UISegmentedControl(items: ["Walk", "Run", "Cycle", "Drive"])
        picker.selectedSegmentIndex = 0
        picker.setTitleTextAttributes([.font: Theme.font(.caption1, .medium)], for: .normal)
        picker.accessibilityLabel = "Travel speed"
        picker.addAction(UIAction { [weak self, weak picker] _ in
            guard let self, let picker, picker.selectedSegmentIndex >= 0 else { return }
            self.stick.mode = self.modes[picker.selectedSegmentIndex]
            self.refreshReadout(deflection: 0)
        }, for: .valueChanged)

        let done = Theme.button("Done", symbol: "checkmark", kind: .primary) { [weak self] in
            self?.finish(message: nil)
        }

        let side = UIStackView(arrangedSubviews: [picker, speedLabel, detailLabel, done])
        side.axis = .vertical
        side.spacing = 8
        side.alignment = .fill
        side.translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView(arrangedSubviews: [pad, side])
        row.axis = .horizontal
        row.spacing = 16
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(row)
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),
        ])

        pad.onChange = { [weak self] bearing, deflection in
            guard let self else { return }
            self.stick.steer(toward: bearing, deflection: deflection)
            self.refreshReadout(deflection: deflection)
        }
    }

    private var lastDeflection = 0.0

    private func refreshReadout(deflection: Double) {
        lastDeflection = deflection
        let speed = stick.mode.speed * deflection
        speedLabel.text = String(format: "%.1f m/s · %.0f km/h", speed, speed * 3.6)
        detailLabel.text = deflection > 0
            ? "Heading \(Int(stick.heading.rounded()))°"
            : "Drag the pad to move"
    }

    /// Starts the stepping loop. Returns false if the service is not connected.
    func start() -> Bool {
        guard session.beginManual(at: stick.position) else { return false }
        loop = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let elapsed = last.duration(to: now)
                last = now
                let dt = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                await self.tick(dt: dt)
            }
        }
        return true
    }

    private func tick(dt: Double) async {
        guard lastDeflection > 0 else { return }
        let next = stick.step(dt: dt)
        do {
            try await session.moveManual(to: next, heading: stick.heading)
            failures = 0
            onMoved?(next)
        } catch {
            failures += 1
            if failures >= 3 { finish(message: "Lost the location service while moving.") }
        }
    }

    func finish(message: String?) {
        guard loop != nil else { return }
        loop?.cancel()
        loop = nil
        session.endManual()
        onFinished?(message)
    }
}
#endif
