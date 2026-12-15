// Live traffic for the app layer: asks Apple Maps how long the trip takes right now and compares
// that to how long it takes on a quiet road. iOS-only.

#if os(iOS)
import Foundation
import MapKit
import GhostedCore

/// What it can and cannot tell you: Apple's ETA is for the trip as a whole, between the two
/// points, by Apple's own preferred road. So it yields one congestion factor per trip, applied to
/// every option's time and to the simulated drive's speed. It does not know which of Ghosted's
/// alternative roads is jammed, and the OSRM router still ranks them by free-flow time.
enum TrafficEstimator {
    static let enabledKey = "GhostedLiveTrafficETA"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Congestion for a trip from `origin` to `destination`: the expected time if leaving now,
    /// against the expected time leaving at 3 a.m. (an empty road). Both come from MapKit's ETA
    /// call. Any failure (offline, rate limit, no route) returns `.unknown`, so the UI says
    /// "Traffic unavailable" and the drive keeps its normal pace; it never invents a delay.
    static func condition(from origin: Coordinate, to destination: Coordinate,
                          now: Date = Date()) async -> TrafficCondition {
        guard isEnabled else { return .unknown }
        let quiet = quietDeparture(after: now)
        async let live = eta(from: origin, to: destination, departing: now)
        async let free = eta(from: origin, to: destination, departing: quiet)
        guard let live = await live, let free = await free else { return .unknown }
        return TrafficCondition.from(expected: live, freeFlow: free)
    }

    /// The next 3 a.m. local time at least a few hours away.
    static func quietDeparture(after date: Date, calendar: Calendar = .current) -> Date {
        let next = calendar.nextDate(after: date, matching: DateComponents(hour: 3, minute: 0),
                                     matchingPolicy: .nextTime) ?? date.addingTimeInterval(86_400)
        return next.timeIntervalSince(date) < 4 * 3600 ? next.addingTimeInterval(86_400) : next
    }

    private static func eta(from a: Coordinate, to b: Coordinate, departing: Date) async -> Double? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: a.cl))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b.cl))
        request.transportType = .automobile
        request.departureDate = departing
        do {
            return try await MKDirections(request: request).calculateETA().expectedTravelTime
        } catch {
            return nil
        }
    }
}
#endif
