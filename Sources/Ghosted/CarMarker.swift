// Car markers for Drive mode: a blue car for the phone's real position and a red car for the
// simulated one, both drawn as the 3D model chosen in Settings (see CarScene.swift). iOS-only.

#if os(iOS)
import GhostedCore
import MapKit
import SceneKit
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

/// A 3D car lying on the map: a transparent SceneKit view that turns to the car's heading
/// relative to the map and tilts to the map's pitch, so it stays on the road as the camera moves.
final class CarMarkerView: MKAnnotationView {
    static let reuse = "car"
    private static let size = CGSize(width: 76, height: 76)

    private let stage = CarStage()
    private var sceneView: SCNView?
    private var lastHeading: Double?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(origin: .zero, size: Self.size)
        let view = stage.makeView(frame: bounds)
        addSubview(view)
        sceneView = view
        displayPriority = .required
        collisionMode = .circle
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Redraws for the annotation, the chosen model and the map's current camera.
    func update(for car: CarAnnotation, mapHeading: Double, mapPitch: Double) {
        let model = AppModel.shared
        stage.show(model.carChoice, paint: car.kind == .real ? Theme.realPosition : Theme.simulated,
                   store: model.carStore, quarterTurns: model.carQuarterTurns)
        // The simulated car leads; the real one sits underneath it when they overlap.
        zPriority = car.kind == .simulated ? .max : .defaultSelected
        alpha = car.isLive ? 1 : 0.55
        // Ease turns the car makes by itself; follow the map's own rotation without lag.
        let heading = car.heading ?? mapHeading
        stage.setHeading(heading - mapHeading, animated: lastHeading != heading)
        lastHeading = heading
        stage.setElevation(mapPitch: mapPitch)
        switch (car.kind, car.isLive) {
        case (.simulated, _): accessibilityLabel = "Simulated location"
        case (.real, true): accessibilityLabel = "Your real location"
        case (.real, false): accessibilityLabel = "Your real location, last known"
        }
    }
}
#endif
