// Stub CoreLocation for the type-check harness. NOT part of any shipped product.
// Only the CLLocationManager surface that BackgroundKeepAlive.swift uses is declared.
//
// Swift 6 infers @MainActor isolation for a bare top-level `let`, so the `kCLLocationAccuracy*`
// constants are marked `nonisolated(unsafe)`. That matches the real SDK, where they are Sendable
// CFString/CFNumber constants, and it stops the harness reporting a false actor-isolation error.

@_exported import Foundation

public typealias CLLocationAccuracy = Double
public nonisolated(unsafe) let kCLLocationAccuracyKilometer: CLLocationAccuracy = 1000
public nonisolated(unsafe) let kCLLocationAccuracyBest: CLLocationAccuracy = -1

public enum CLAuthorizationStatus: Int32, Sendable {
    case notDetermined = 0
    case restricted = 1
    case denied = 2
    case authorizedAlways = 3
    case authorizedWhenInUse = 4
}

public enum CLAccuracyAuthorization: Int, Sendable {
    case fullAccuracy = 0
    case reducedAccuracy = 1
}

open class CLLocation: NSObject {
    open var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D() }
    open var horizontalAccuracy: CLLocationAccuracy { 0 }
    open var timestamp: Date { Date() }
    open var course: CLLocationDirection { -1 }
    open var speed: CLLocationSpeed { -1 }
}

open class CLLocationManager: NSObject {
    weak open var delegate: (any CLLocationManagerDelegate)?
    open var desiredAccuracy: CLLocationAccuracy = 0
    open var distanceFilter: CLLocationAccuracy = 0
    open var pausesLocationUpdatesAutomatically: Bool = true
    open var allowsBackgroundLocationUpdates: Bool = false
    open var showsBackgroundLocationIndicator: Bool = false
    open var authorizationStatus: CLAuthorizationStatus { .notDetermined }
    open var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
    open func requestTemporaryFullAccuracyAuthorization(withPurposeKey purposeKey: String, completion: (@Sendable (Error?) -> Void)? = nil) {}
    open func requestWhenInUseAuthorization() {}
    open func requestAlwaysAuthorization() {}
    open func startUpdatingLocation() {}
    open func stopUpdatingLocation() {}
}

public protocol CLLocationManagerDelegate: NSObjectProtocol {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager)
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation])
}

// Used by the map screens (MapKit re-exports CoreLocation).
public typealias CLLocationDegrees = Double
public typealias CLLocationDistance = Double
public typealias CLLocationDirection = Double
public typealias CLLocationSpeed = Double

public struct CLLocationCoordinate2D: Sendable {
    public var latitude: CLLocationDegrees
    public var longitude: CLLocationDegrees
    public init() { latitude = 0; longitude = 0 }
    public init(latitude: CLLocationDegrees, longitude: CLLocationDegrees) {
        self.latitude = latitude
        self.longitude = longitude
    }
}
