// Car markers for Drive mode: a blue car for the phone's real position and a red car for the
// simulated one. iOS-only.

#if os(iOS)
import GhostedCore
import MapKit
import UIKit

/// A car on the Drive map. One instance per car lives on the map and is moved, not replaced.
final class CarAnnotation: MKPointAnnotation {
    enum Kind { case real, simulated }

    let kind: Kind
    /// Direction of travel in degrees from true north, if known.
    var heading: Double?
    /// False when the real fix is the last one before a simulation took over.
    var isLive = true

    init(kind: Kind) {
        self.kind = kind
        super.init()
        title = kind == .real ? "Your real location" : MapStyle.positionTitle
    }
}

/// A top-down car, shaded so it reads as 3D, laid flat on the tilted map: the view turns to
/// the car's heading relative to the map and leans back by the map's pitch.
final class CarMarkerView: MKAnnotationView {
    static let reuse = "car"
    private static let size = CGSize(width: 26, height: 46)

    private let body = UIImageView()
    private var kind: CarAnnotation.Kind = .simulated

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(origin: .zero, size: Self.size)
        body.frame = bounds
        addSubview(body)
        displayPriority = .required
        collisionMode = .circle
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Redraws for the annotation and the map's current camera.
    func update(for car: CarAnnotation, mapHeading: Double, mapPitch: Double) {
        if body.image == nil || kind != car.kind {
            kind = car.kind
            body.image = Self.image(color: car.kind == .real ? Theme.realPosition : Theme.simulated)
        }
        // The simulated car leads; the real one sits underneath it when they overlap.
        zPriority = car.kind == .simulated ? .max : .defaultSelected
        alpha = car.isLive ? 1 : 0.55
        let relative = ((car.heading ?? mapHeading) - mapHeading) * .pi / 180
        var t = CATransform3DIdentity
        t.m34 = -1 / 300
        t = CATransform3DRotate(t, CGFloat(min(mapPitch, 65) * .pi / 180), 1, 0, 0)
        t = CATransform3DRotate(t, CGFloat(relative), 0, 0, 1)
        layer.transform = t
        switch (car.kind, car.isLive) {
        case (.simulated, _): accessibilityLabel = "Simulated location"
        case (.real, true): accessibilityLabel = "Your real location"
        case (.real, false): accessibilityLabel = "Your real location, last known"
        }
    }

    /// Drawn once per colour. Front of the car points up.
    static func image(color: UIColor) -> UIImage {
        let w = size.width, h = size.height
        return UIGraphicsImageRenderer(size: size).image { _ in
            // Contact shadow, so the car sits on the road rather than floating above it.
            UIColor(white: 0, alpha: 0.35).setFill()
            UIBezierPath(ovalIn: CGRect(x: 1, y: 4, width: w - 2, height: h - 4)).fill()

            // Body: a dark rim under the paint gives the sides a rounded edge.
            let shell = CGRect(x: 2, y: 1, width: w - 4, height: h - 4)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: shell.insetBy(dx: -1.5, dy: -1.5), cornerRadius: w * 0.45).fill()
            color.setFill()
            UIBezierPath(roundedRect: shell, cornerRadius: w * 0.42).fill()
            UIColor(white: 0, alpha: 0.28).setFill()
            UIBezierPath(roundedRect: shell, cornerRadius: w * 0.42).fill()
            color.setFill()
            UIBezierPath(roundedRect: shell.insetBy(dx: 2.5, dy: 2), cornerRadius: w * 0.36).fill()

            // Bonnet highlight along the centre line.
            UIColor(white: 1, alpha: 0.22).setFill()
            UIBezierPath(roundedRect: CGRect(x: w / 2 - 3, y: 4, width: 6, height: h * 0.22), cornerRadius: 3).fill()

            // Windscreen, roof and rear window.
            let glass = UIColor(white: 0.05, alpha: 0.88)
            glass.setFill()
            UIBezierPath(roundedRect: CGRect(x: 5, y: h * 0.28, width: w - 10, height: h * 0.17), cornerRadius: 4).fill()
            UIBezierPath(roundedRect: CGRect(x: 6, y: h * 0.72, width: w - 12, height: h * 0.1), cornerRadius: 3).fill()
            UIColor(white: 1, alpha: 0.25).setFill()
            UIBezierPath(roundedRect: CGRect(x: 7, y: h * 0.3, width: w * 0.22, height: 2), cornerRadius: 1).fill()
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 5.5, y: h * 0.46, width: w - 11, height: h * 0.25), cornerRadius: 3).fill()
            UIColor(white: 1, alpha: 0.14).setFill()
            UIBezierPath(roundedRect: CGRect(x: 5.5, y: h * 0.46, width: w - 11, height: h * 0.25), cornerRadius: 3).fill()

            // Headlights and tail lights.
            UIColor(white: 1, alpha: 0.95).setFill()
            UIBezierPath(ovalIn: CGRect(x: 4.5, y: 2.5, width: 4, height: 2.5)).fill()
            UIBezierPath(ovalIn: CGRect(x: w - 8.5, y: 2.5, width: 4, height: 2.5)).fill()
            UIColor(red: 0.55, green: 0, blue: 0.05, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 4.5, y: h - 6.5, width: 4, height: 2)).fill()
            UIBezierPath(ovalIn: CGRect(x: w - 8.5, y: h - 6.5, width: 4, height: 2)).fill()

            // Mirrors.
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: h * 0.32, width: 3, height: 3), cornerRadius: 1).fill()
            UIBezierPath(roundedRect: CGRect(x: w - 3, y: h * 0.32, width: 3, height: 3), cornerRadius: 1).fill()
        }
    }
}
#endif
