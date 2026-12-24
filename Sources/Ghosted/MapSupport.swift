// Map pieces shared by the Map tab and Drive mode: annotations, overlays and their views. iOS-only.

#if os(iOS)
import MapKit
import UIKit
import GhostedCore

extension Coordinate {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension CLLocationCoordinate2D {
    var ghosted: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
}

extension CameraNode {
    /// Compass text for the camera's facing, or nil when the export does not say.
    var facingText: String? {
        guard let direction, direction.isFinite else { return nil }
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = (direction.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let name = names[Int((normalized / 45).rounded()) % 8]
        return "\(name) · \(Int(normalized.rounded()))°"
    }
}

extension HazardKind {
    /// SF Symbol for the map pin.
    var symbol: String {
        switch self {
        case .alpr: return "video.fill"
        case .speedCamera: return "speedometer"
        case .redLightCamera: return "light.beacon.max.fill"
        case .tollBooth: return "dollarsign"
        @unknown default: return "video.fill"
        }
    }

    @MainActor var tint: UIColor {
        switch self {
        case .alpr: return Theme.camera
        case .speedCamera: return .systemOrange
        case .redLightCamera: return .systemRed
        case .tollBooth: return .systemGreen
        @unknown default: return Theme.camera
        }
    }
}

/// A camera pin. Not main-actor isolated: MapKit reads `coordinate` from its own machinery.
final class CameraAnnotation: NSObject, MKAnnotation {
    let camera: CameraNode
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?

    init(_ camera: CameraNode) {
        self.camera = camera
        coordinate = camera.coordinate.cl
        title = camera.kind.title
        subtitle = camera.facingText.map { "Faces \($0)" }
        super.init()
    }
}

/// A saved pin on the map.
final class PinAnnotation: NSObject, MKAnnotation {
    let place: SavedLocation
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(_ place: SavedLocation) {
        self.place = place
        coordinate = place.coordinate.cl
        title = place.name
        super.init()
    }
}

/// The phone's real position. One instance lives on the map and is moved, not replaced.
final class RealLocationAnnotation: MKPointAnnotation {
    var isLive = true

    override init() {
        super.init()
        title = "Your real location"
    }
}

/// The time bubble Google-style on each route option ("22 min · 1 camera").
final class RouteBubbleAnnotation: NSObject, MKAnnotation {
    let kind: RouteOptionKind
    let coordinate: CLLocationCoordinate2D
    let text: String
    let cameraCount: Int

    init(kind: RouteOptionKind, coordinate: CLLocationCoordinate2D, text: String, cameraCount: Int) {
        self.kind = kind
        self.coordinate = coordinate
        self.text = text
        self.cameraCount = cameraCount
        super.init()
    }
}

enum MapStyle {
    static let cameraReuse = "camera"
    static let bubbleReuse = "bubble"
    static let positionReuse = "position"
    static let pinReuse = "pin"
    static let realReuse = "real"
    /// Title of the simulated-position annotation in Drive mode.
    static let positionTitle = "Simulated position"

    /// The planning map in the chosen look, with the chosen kinds of places pinned. Places can
    /// be tapped for directions.
    /// Every reuse identifier `view(for:on:selectedKind:)` dequeues. MapKit raises an exception
    /// (and the app aborts) when `dequeueReusableAnnotationView(withIdentifier:for:)` is asked
    /// for one that was never registered, so each configure path must call this.
    /// A reused or new annotation view. Uses the dequeue that returns nil rather than the
    /// `for:` variant, which raises an Objective-C exception (and aborts the app) whenever an
    /// identifier was not registered on this map.
    @MainActor
    static func reuse<V: MKAnnotationView>(_ identifier: String, for annotation: any MKAnnotation,
                                           on map: MKMapView,
                                           make: (any MKAnnotation, String) -> V) -> V {
        if let view = map.dequeueReusableAnnotationView(withIdentifier: identifier) as? V {
            view.annotation = annotation
            return view
        }
        return make(annotation, identifier)
    }

    @MainActor
    static func registerViews(on map: MKMapView) {
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: cameraReuse)
        map.register(RouteBubbleView.self, forAnnotationViewWithReuseIdentifier: bubbleReuse)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: positionReuse)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: pinReuse)
        map.register(RealLocationView.self, forAnnotationViewWithReuseIdentifier: realReuse)
    }

    @MainActor
    static func configure(_ map: MKMapView, look: MapLook, places: PlaceFilter, traffic: Bool = false) {
        registerViews(on: map)
        switch look {
        case .standard, .muted, .dark:
            let config = MKStandardMapConfiguration(elevationStyle: .realistic,
                                                    emphasisStyle: look == .muted ? .muted : .default)
            config.pointOfInterestFilter = places.filter
            config.showsTraffic = traffic
            map.preferredConfiguration = config
        case .satellite:
            map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
        case .hybrid:
            let config = MKHybridMapConfiguration(elevationStyle: .realistic)
            config.pointOfInterestFilter = places.filter
            config.showsTraffic = traffic
            map.preferredConfiguration = config
        }
        map.overrideUserInterfaceStyle = look == .dark ? .dark : .unspecified
        map.selectableMapFeatures = places == .none || look == .satellite ? [] : [.pointsOfInterest]
        // Realistic elevation above is what lets MapKit draw the 3D globe when zoomed far out;
        // tilting must stay on or the globe is skipped for a flat world map.
        map.isPitchEnabled = true
        map.showsBuildings = true
        map.showsCompass = true
        map.showsScale = false
    }

    /// Desaturated base so routes and pins stand out (docs/UI-DESIGN.md, "Visual system").
    @MainActor
    static func configure(_ map: MKMapView, driving: Bool, traffic: Bool = false) {
        let config = MKStandardMapConfiguration(elevationStyle: driving ? .realistic : .flat,
                                                emphasisStyle: .muted)
        config.pointOfInterestFilter = driving ? .excludingAll : .includingAll
        config.showsTraffic = traffic
        map.preferredConfiguration = config
        map.showsBuildings = true
        map.showsCompass = !driving
        map.showsScale = false
        registerViews(on: map)
    }

    /// Polylines are tagged through `title`: the option kind's raw value, or "drive".
    @MainActor
    static func line(_ coordinates: [Coordinate], tag: String) -> MKPolyline {
        let points = coordinates.map(\.cl)
        let line = MKPolyline(coordinates: points, count: points.count)
        line.title = tag
        return line
    }

    @MainActor
    static func renderer(for overlay: any MKOverlay, selectedTag: String?) -> MKOverlayRenderer {
        if let circle = overlay as? MKCircle {
            let r = MKCircleRenderer(circle: circle)
            r.fillColor = Theme.camera.withAlphaComponent(0.14)
            r.strokeColor = Theme.camera.withAlphaComponent(0.6)
            r.lineWidth = 1
            return r
        }
        if let line = overlay as? MKPolyline {
            let r = MKPolylineRenderer(polyline: line)
            let selected = line.title == selectedTag || line.title == "drive"
            r.strokeColor = selected ? Theme.route : Theme.routeAlternative.withAlphaComponent(0.75)
            r.lineWidth = selected ? 7 : 5
            r.lineCap = .round
            r.lineJoin = .round
            return r
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    /// Camera pin: amber marker with a camera glyph, clustered when dense.
    @MainActor
    static func view(for annotation: any MKAnnotation, on map: MKMapView,
                     selectedKind: RouteOptionKind?) -> MKAnnotationView? {
        if let camera = annotation as? CameraAnnotation {
            let v = reuse(cameraReuse, for: camera, on: map) { MKMarkerAnnotationView(annotation: $0, reuseIdentifier: $1) }
            do {
                let marker = v
                marker.markerTintColor = camera.camera.kind.tint
                marker.glyphImage = UIImage(systemName: camera.camera.kind.symbol)
                marker.clusteringIdentifier = camera.camera.kind.rawValue
                marker.displayPriority = .defaultHigh
                marker.titleVisibility = .hidden
                marker.subtitleVisibility = .hidden
            }
            v.accessibilityLabel = camera.camera.kind.title + (camera.camera.facingText.map { ", faces \($0)" } ?? "")
            return v
        }
        if let cluster = annotation as? MKClusterAnnotation {
            let v = MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: nil)
            v.markerTintColor = Theme.camera
            v.glyphText = "\(cluster.memberAnnotations.count)"
            v.accessibilityLabel = "\(cluster.memberAnnotations.count) cameras and toll points"
            return v
        }
        if let bubble = annotation as? RouteBubbleAnnotation {
            let v = reuse(bubbleReuse, for: bubble, on: map) { RouteBubbleView(annotation: $0, reuseIdentifier: $1) }
            v.configure(bubble, selected: bubble.kind == selectedKind)
            return v
        }
        if let point = annotation as? MKPointAnnotation, point.title == positionTitle {
            let v = reuse(positionReuse, for: annotation, on: map) { MKMarkerAnnotationView(annotation: $0, reuseIdentifier: $1) }
            do {
                let marker = v
                marker.markerTintColor = Theme.simulated
                marker.glyphImage = UIImage(systemName: "location.north.fill")
                marker.displayPriority = .required
                marker.titleVisibility = .hidden
            }
            v.accessibilityLabel = "Simulated location"
            return v
        }
        if let pin = annotation as? PinAnnotation {
            let v = reuse(pinReuse, for: pin, on: map) { MKMarkerAnnotationView(annotation: $0, reuseIdentifier: $1) }
            do {
                let marker = v
                marker.markerTintColor = pinColor(pin.place.resolvedKind)
                marker.glyphImage = UIImage(systemName: pin.place.resolvedKind.symbol)
                marker.displayPriority = .defaultHigh
                marker.titleVisibility = .adaptive
                marker.subtitleVisibility = .hidden
            }
            v.accessibilityLabel = "\(pin.place.resolvedKind.title): \(pin.place.name)"
            return v
        }
        if let real = annotation as? RealLocationAnnotation {
            let v = reuse(realReuse, for: real, on: map) { RealLocationView(annotation: $0, reuseIdentifier: $1) }
            v.configure(live: real.isLive)
            return v
        }
        return nil
    }

    static func pinColor(_ kind: PinKind) -> UIColor {
        switch kind {
        case .home: return .systemGreen
        case .work: return .systemTeal
        case .favourite: return .systemOrange
        case .food: return .systemPink
        case .nature: return .systemGreen
        case .pin: return .systemRed
        @unknown default: return .systemRed
        }
    }

    /// Up to `limit` cameras inside the visible region, for pins. A national export can hold
    /// tens of thousands; adding them all would stall MapKit.
    static func cameras(in region: MKCoordinateRegion, from index: CameraQuadtree, limit: Int = 400) -> [CameraNode] {
        let rect = GeoRect(minLat: region.center.latitude - region.span.latitudeDelta / 2,
                           maxLat: region.center.latitude + region.span.latitudeDelta / 2,
                           minLon: region.center.longitude - region.span.longitudeDelta / 2,
                           maxLon: region.center.longitude + region.span.longitudeDelta / 2)
        var found: [CameraNode] = []
        index.query(in: rect) { cam in
            if found.count < limit { found.append(cam) }
        }
        return found
    }

    static func region(fitting coordinates: [Coordinate], padding: Double = 1.3) -> MKCoordinateRegion? {
        guard let first = coordinates.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in coordinates {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max((maxLat - minLat) * padding, 0.005),
                                    longitudeDelta: max((maxLon - minLon) * padding, 0.005))
        return MKCoordinateRegion(center: center, span: span)
    }
}

/// The pill label MapKit shows for each route option.
final class RouteBubbleView: MKAnnotationView {
    private let label = UILabel()
    private let pill = UIView()

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        pill.layer.cornerRadius = 12
        pill.layer.cornerCurve = .continuous
        pill.translatesAutoresizingMaskIntoConstraints = false
        label.font = Theme.digits(.caption1, .semibold)
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        addSubview(pill)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        frame = CGRect(x: 0, y: 0, width: 110, height: 28)
        displayPriority = .required
        collisionMode = .rectangle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ bubble: RouteBubbleAnnotation, selected: Bool) {
        annotation = bubble
        label.text = bubble.text
        pill.backgroundColor = selected ? Theme.route : .systemBackground
        label.textColor = selected ? .white : .label
        zPriority = selected ? .max : .defaultUnselected
        accessibilityLabel = "\(bubble.kind.title) route, \(bubble.text)"
    }
}

/// The real-position dot: system blue with a white ring while live, a hollow ring once the
/// fix is old because a simulation took over.
final class RealLocationView: MKAnnotationView {
    private let dot = UIView()

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        dot.frame = bounds
        dot.layer.cornerRadius = 12
        dot.layer.borderWidth = 3
        addSubview(dot)
        displayPriority = .required
        collisionMode = .circle
        isAccessibilityElement = true
        configure(live: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(live: Bool) {
        dot.backgroundColor = live ? .systemBlue : UIColor.systemBlue.withAlphaComponent(0.25)
        dot.layer.borderColor = (live ? UIColor.white : UIColor.systemBlue).cgColor
        accessibilityLabel = live ? "Your real location" : "Your real location, last known"
    }
}


/// How the planning map looks.
enum MapLook: String, CaseIterable {
    case muted, standard, dark, satellite, hybrid

    var title: String {
        switch self {
        case .muted: return "Muted"
        case .standard: return "Standard"
        case .dark: return "Dark"
        case .satellite: return "Satellite"
        case .hybrid: return "Hybrid"
        }
    }

    var symbol: String {
        switch self {
        case .muted: return "map"
        case .standard: return "map.fill"
        case .dark: return "moon.fill"
        case .satellite: return "globe.americas.fill"
        case .hybrid: return "square.2.layers.3d"
        }
    }
}

/// Which kinds of places get pins on the planning map.
enum PlaceFilter: String, CaseIterable {
    case all, food, fuel, parking, shopping, outdoors, transit, none

    var title: String {
        switch self {
        case .all: return "All places"
        case .food: return "Food & drink"
        case .fuel: return "Fuel & charging"
        case .parking: return "Parking"
        case .shopping: return "Shopping"
        case .outdoors: return "Parks & outdoors"
        case .transit: return "Transit"
        case .none: return "No places"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "mappin.and.ellipse"
        case .food: return "fork.knife"
        case .fuel: return "fuelpump.fill"
        case .parking: return "parkingsign"
        case .shopping: return "bag.fill"
        case .outdoors: return "tree.fill"
        case .transit: return "tram.fill"
        case .none: return "mappin.slash"
        }
    }

    var filter: MKPointOfInterestFilter {
        switch self {
        case .all: return .includingAll
        case .none: return .excludingAll
        case .food: return MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery, .brewery, .winery, .foodMarket])
        case .fuel: return MKPointOfInterestFilter(including: [.gasStation, .evCharger])
        case .parking: return MKPointOfInterestFilter(including: [.parking])
        case .shopping: return MKPointOfInterestFilter(including: [.store, .foodMarket, .pharmacy])
        case .outdoors: return MKPointOfInterestFilter(including: [.park, .nationalPark, .beach, .campground, .marina])
        case .transit: return MKPointOfInterestFilter(including: [.publicTransport, .airport])
        }
    }
}

// MARK: - Units

extension Format {
    /// Miles and mph in the regions that use them on the road, kilometres elsewhere.
    static let usesImperialUnits = Format.usesMilesPerHour(regionCode: Locale.current.region?.identifier)

    /// A distance in the user's units. Use this on screen; `Format.distance(_:)` stays metric.
    static func local(_ meters: Double) -> String { distance(meters, imperial: usesImperialUnits) }

    /// A short radius for settings: whole metres, or whole feet, so each 25 m step shows.
    static func localPrecise(_ meters: Double) -> String {
        usesImperialUnits ? "\(Int((meters * 3.28084).rounded())) ft" : "\(Int(meters.rounded())) m"
    }
}
#endif
