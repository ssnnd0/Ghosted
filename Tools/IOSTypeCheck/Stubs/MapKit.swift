// Stub MapKit for the type-check harness. NOT part of any shipped product.
// Only the surface the Map tab and Drive mode use (MapSupport, MapViewController,
// DriveViewController).
//
// Fidelity notes:
//   * MKMapView and the annotation views are UIViews, so they are main-actor isolated like UIKit.
//   * MKAnnotation's `title`/`subtitle` are optional protocol requirements in Objective-C; the
//     stub gives them defaults so a conforming class need not declare them, as on device.
//   * MKLocalSearch and its Response are *not* main-actor isolated here, so the call from the
//     map screen is checked under the stricter assumption.

@_exported import UIKit
@_exported import CoreLocation

public struct MKCoordinateSpan: Sendable {
    public var latitudeDelta: CLLocationDegrees
    public var longitudeDelta: CLLocationDegrees
    public init(latitudeDelta: CLLocationDegrees, longitudeDelta: CLLocationDegrees) {
        self.latitudeDelta = latitudeDelta
        self.longitudeDelta = longitudeDelta
    }
}

public struct MKCoordinateRegion: Sendable {
    public var center: CLLocationCoordinate2D
    public var span: MKCoordinateSpan
    public init(center: CLLocationCoordinate2D, span: MKCoordinateSpan) {
        self.center = center
        self.span = span
    }
    public init(center: CLLocationCoordinate2D, latitudinalMeters: CLLocationDistance, longitudinalMeters: CLLocationDistance) {
        self.center = center
        self.span = MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0)
    }
}

public protocol MKAnnotation: NSObjectProtocol {
    var coordinate: CLLocationCoordinate2D { get }
    var title: String? { get }
    var subtitle: String? { get }
}
extension MKAnnotation {
    public var title: String? { nil }
    public var subtitle: String? { nil }
}

public protocol MKOverlay: MKAnnotation {}

open class MKShape: NSObject, MKAnnotation {
    open var title: String?
    open var subtitle: String?
    open var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D() }
}

open class MKPointAnnotation: MKShape {
    private var _coordinate = CLLocationCoordinate2D()
    open override var coordinate: CLLocationCoordinate2D {
        get { _coordinate }
        set { _coordinate = newValue }
    }
}

open class MKMultiPoint: MKShape {}
open class MKPolyline: MKMultiPoint, MKOverlay {
    public convenience init(coordinates: UnsafePointer<CLLocationCoordinate2D>, count: Int) { self.init() }
}
open class MKCircle: MKShape, MKOverlay {
    public convenience init(center: CLLocationCoordinate2D, radius: CLLocationDistance) { self.init() }
}

@MainActor open class MKClusterAnnotation: NSObject, MKAnnotation {
    nonisolated public var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D() }
    open var memberAnnotations: [any MKAnnotation] { [] }
}

public enum MKOverlayLevel: Int, Sendable { case aboveRoads, aboveLabels }

@MainActor open class MKOverlayRenderer: NSObject {
    public init(overlay: any MKOverlay) { super.init() }
}
open class MKOverlayPathRenderer: MKOverlayRenderer {
    open var fillColor: UIColor?
    open var strokeColor: UIColor?
    open var lineWidth: CGFloat = 0
    open var lineCap: CGLineCap = .round
    open var lineJoin: CGLineJoin = .round
}
open class MKPolylineRenderer: MKOverlayPathRenderer {
    public init(polyline: MKPolyline) { super.init(overlay: polyline) }
}
open class MKCircleRenderer: MKOverlayPathRenderer {
    public init(circle: MKCircle) { super.init(overlay: circle) }
}

public struct MKFeatureDisplayPriority: RawRepresentable, Sendable {
    public let rawValue: Float
    public init(rawValue: Float) { self.rawValue = rawValue }
    public static let required = MKFeatureDisplayPriority(rawValue: 1000)
    public static let defaultHigh = MKFeatureDisplayPriority(rawValue: 750)
    public static let defaultLow = MKFeatureDisplayPriority(rawValue: 250)
}
public struct MKAnnotationViewZPriority: RawRepresentable, Sendable {
    public let rawValue: Float
    public init(rawValue: Float) { self.rawValue = rawValue }
    public static let max = MKAnnotationViewZPriority(rawValue: 1000)
    public static let defaultSelected = MKAnnotationViewZPriority(rawValue: 1000)
    public static let defaultUnselected = MKAnnotationViewZPriority(rawValue: 500)
    public static let min = MKAnnotationViewZPriority(rawValue: 0)
}
public enum MKAnnotationViewCollisionMode: Int, Sendable { case rectangle, circle, none }
public enum MKFeatureVisibility: Int, Sendable { case adaptive, hidden, visible }

open class MKAnnotationView: UIView {
    public init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    public required init?(coder: NSCoder) { fatalError() }
    open var annotation: (any MKAnnotation)?
    open var displayPriority: MKFeatureDisplayPriority = .required
    open var zPriority: MKAnnotationViewZPriority = .defaultUnselected
    open var collisionMode: MKAnnotationViewCollisionMode = .rectangle
    open var clusteringIdentifier: String?
}

open class MKMarkerAnnotationView: MKAnnotationView {
    open var markerTintColor: UIColor?
    open var glyphImage: UIImage?
    open var glyphText: String?
    open var titleVisibility: MKFeatureVisibility = .adaptive
    open var subtitleVisibility: MKFeatureVisibility = .adaptive
}

public struct MKPointOfInterestCategory: Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let restaurant = Self(rawValue: "restaurant"), cafe = Self(rawValue: "cafe"),
        bakery = Self(rawValue: "bakery"), brewery = Self(rawValue: "brewery"), winery = Self(rawValue: "winery"),
        foodMarket = Self(rawValue: "foodMarket"), gasStation = Self(rawValue: "gasStation"),
        evCharger = Self(rawValue: "evCharger"), parking = Self(rawValue: "parking"), store = Self(rawValue: "store"),
        pharmacy = Self(rawValue: "pharmacy"), park = Self(rawValue: "park"), nationalPark = Self(rawValue: "nationalPark"),
        beach = Self(rawValue: "beach"), campground = Self(rawValue: "campground"), marina = Self(rawValue: "marina"),
        publicTransport = Self(rawValue: "publicTransport"), airport = Self(rawValue: "airport")
}

public final class MKPointOfInterestFilter: NSObject, Sendable {
    public override init() {}
    public init(including categories: [MKPointOfInterestCategory]) {}
    public static let includingAll = MKPointOfInterestFilter()
    public static let excludingAll = MKPointOfInterestFilter()
}

public struct MKMapFeatureOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let pointsOfInterest = MKMapFeatureOptions(rawValue: 1)
}

open class MKMapFeatureAnnotation: NSObject, MKAnnotation {
    open var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D() }
    open var title: String? { nil }
}

@MainActor open class MKMapConfiguration: NSObject {
    public enum ElevationStyle: Int, Sendable { case flat, realistic }
}
open class MKStandardMapConfiguration: MKMapConfiguration {
    public enum EmphasisStyle: Int, Sendable { case `default`, muted }
    public init(elevationStyle: ElevationStyle, emphasisStyle: EmphasisStyle) { super.init() }
    open var pointOfInterestFilter: MKPointOfInterestFilter?
    open var showsTraffic: Bool = false
}
open class MKHybridMapConfiguration: MKMapConfiguration {
    public init(elevationStyle: ElevationStyle) { super.init() }
    open var pointOfInterestFilter: MKPointOfInterestFilter?
    open var showsTraffic: Bool = false
}
open class MKImageryMapConfiguration: MKMapConfiguration {
    public init(elevationStyle: ElevationStyle) { super.init() }
}

@MainActor open class MKMapCamera: NSObject {
    public init(lookingAtCenter centerCoordinate: CLLocationCoordinate2D, fromDistance distance: CLLocationDistance,
                pitch: CGFloat, heading: CLLocationDirection) { super.init() }
    open var heading: CLLocationDirection = 0
    open var pitch: CGFloat = 0
}

@MainActor public protocol MKMapViewDelegate: NSObjectProtocol {
    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer
    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView?
    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool)
    func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation)
    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView)
}
extension MKMapViewDelegate {
    public func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer { MKOverlayRenderer(overlay: overlay) }
    public func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? { nil }
    public func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {}
    public func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {}
    public func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {}
}

open class MKMapView: UIView {
    weak open var delegate: (any MKMapViewDelegate)?
    open var preferredConfiguration: MKMapConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
    open var region = MKCoordinateRegion(center: CLLocationCoordinate2D(), span: MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0))
    open var camera: MKMapCamera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(), fromDistance: 0, pitch: 0, heading: 0)
    open var showsBuildings: Bool = true
    open var selectableMapFeatures: MKMapFeatureOptions = []
    open var showsCompass: Bool = true
    open var showsScale: Bool = false
    open var isPitchEnabled: Bool = true
    open var annotations: [any MKAnnotation] { [] }
    open var overlays: [any MKOverlay] { [] }
    open func setRegion(_ region: MKCoordinateRegion, animated: Bool) {}
    open func setCenter(_ coordinate: CLLocationCoordinate2D, animated: Bool) {}
    open func setCamera(_ camera: MKMapCamera, animated: Bool) {}
    open func register(_ viewClass: AnyClass?, forAnnotationViewWithReuseIdentifier identifier: String) {}
    open func view(for annotation: any MKAnnotation) -> MKAnnotationView? { nil }
    open func dequeueReusableAnnotationView(withIdentifier identifier: String) -> MKAnnotationView? { nil }
    open func dequeueReusableAnnotationView(withIdentifier identifier: String, for annotation: any MKAnnotation) -> MKAnnotationView {
        MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
    }
    open func addAnnotation(_ annotation: any MKAnnotation) {}
    open func addAnnotations(_ annotations: [any MKAnnotation]) {}
    open func removeAnnotation(_ annotation: any MKAnnotation) {}
    open func removeAnnotations(_ annotations: [any MKAnnotation]) {}
    open func addOverlay(_ overlay: any MKOverlay, level: MKOverlayLevel) {}
    open func removeOverlays(_ overlays: [any MKOverlay]) {}
    open func removeOverlay(_ overlay: any MKOverlay) {}
    open func deselectAnnotation(_ annotation: (any MKAnnotation)?, animated: Bool) {}
    open func showAnnotations(_ annotations: [any MKAnnotation], animated: Bool) {}
    open func convert(_ point: CGPoint, toCoordinateFrom view: UIView?) -> CLLocationCoordinate2D { CLLocationCoordinate2D() }
    open func convert(_ coordinate: CLLocationCoordinate2D, toPointTo view: UIView?) -> CGPoint { .zero }
}

open class MKPlacemark: NSObject {
    public init(coordinate: CLLocationCoordinate2D) {}
    public override init() {}
    open var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D() }
    open var title: String? { nil }
}
open class MKMapItem: NSObject {
    public init(placemark: MKPlacemark) {}
    open var placemark: MKPlacemark { MKPlacemark() }
    open var name: String?
    public static func forCurrentLocation() -> MKMapItem { MKMapItem(placemark: MKPlacemark()) }
}

public enum MKDirectionsTransportType: UInt, Sendable { case automobile = 1, walking = 2 }
open class MKDirections: NSObject {
    open class Request: NSObject {
        open var source: MKMapItem?
        open var destination: MKMapItem?
        open var transportType: MKDirectionsTransportType = .automobile
        open var departureDate: Date?
    }
    public struct ETAResponse: Sendable {
        public var expectedTravelTime: TimeInterval { 0 }
        public var distance: CLLocationDistance { 0 }
    }
    public init(request: Request) { super.init() }
    open func calculateETA() async throws -> ETAResponse { ETAResponse() }
    open func cancel() {}
}

open class MKLocalSearchCompletion: NSObject {
    open var title: String { "" }
    open var subtitle: String { "" }
}

public protocol MKLocalSearchCompleterDelegate: NSObjectProtocol {
    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter)
    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error)
}

@MainActor open class MKLocalSearchCompleter: NSObject {
    public struct ResultType: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let address = ResultType(rawValue: 1)
        public static let pointOfInterest = ResultType(rawValue: 2)
        public static let query = ResultType(rawValue: 4)
    }
    public override init() {}
    weak open var delegate: (any MKLocalSearchCompleterDelegate)?
    open var queryFragment: String = ""
    open var region = MKCoordinateRegion(center: CLLocationCoordinate2D(), span: MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0))
    open var resultTypes: ResultType = [.address, .pointOfInterest, .query]
    open var results: [MKLocalSearchCompletion] { [] }
    open func cancel() {}
}

open class MKLocalSearch: NSObject {
    open class Request: NSObject {
        public override init() {}
        public init(completion: MKLocalSearchCompletion) {}
        open var naturalLanguageQuery: String?
        open var region = MKCoordinateRegion(center: CLLocationCoordinate2D(), span: MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0))
    }
    open class Response: NSObject {
        open var mapItems: [MKMapItem] { [] }
    }
    public init(request: Request) {}
    open func start() async throws -> Response { Response() }
}
