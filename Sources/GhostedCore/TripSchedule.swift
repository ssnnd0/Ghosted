// Trips set to start later. iOS cannot launch Ghosted on a timer, so a schedule only fires while
// the app is running (kept alive in the background) or when it is opened within the grace
// period. A local notification reminds the user at the time. This type holds the rules; the app
// layer owns the clock, the notification and the storage.

import Foundation

public struct ScheduledTrip: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var mode: LocationMode
    public var destination: Coordinate
    public var startAt: Date
    public var createdAt: Date
}

public struct TripSchedule: Equatable, Sendable, Codable {
    public private(set) var items: [ScheduledTrip] = []

    /// A trip is still started if the app wakes up this late. Later than this it is dropped
    /// as missed, so an old plan never fires hours after the user forgot it.
    public static let grace: TimeInterval = 15 * 60
    public static let maxItems = 20
    public static let maxNameLength = 60

    public init() {}

    public enum ScheduleError: Error, Equatable, LocalizedError {
        case inPast
        case tooMany
        case invalidDestination
        public var errorDescription: String? {
            switch self {
            case .inPast: return "Pick a time in the future."
            case .tooMany: return "You can schedule up to \(TripSchedule.maxItems) trips. Remove one first."
            case .invalidDestination: return "That destination isn't a valid map position."
            }
        }
    }

    @discardableResult
    public mutating func add(name: String, mode: LocationMode, destination: Coordinate,
                             at start: Date, now: Date = Date()) throws -> ScheduledTrip {
        guard destination.latitude.isFinite, destination.longitude.isFinite,
              abs(destination.latitude) <= 90, abs(destination.longitude) <= 180 else {
            throw ScheduleError.invalidDestination
        }
        guard start > now else { throw ScheduleError.inPast }
        guard items.count < Self.maxItems else { throw ScheduleError.tooMany }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        let trip = ScheduledTrip(id: UUID(), name: trimmed.isEmpty ? "Scheduled trip" : trimmed,
                                 mode: mode, destination: destination, startAt: start, createdAt: now)
        items.append(trip)
        items.sort { $0.startAt < $1.startAt }
        return trip
    }

    public mutating func remove(id: UUID) { items.removeAll { $0.id == id } }

    /// Removes and returns what should start now (earliest first), and what was missed.
    public mutating func take(now: Date = Date()) -> (due: [ScheduledTrip], missed: [ScheduledTrip]) {
        let ready = items.filter { $0.startAt <= now }
        guard !ready.isEmpty else { return ([], []) }
        let due = ready.filter { now.timeIntervalSince($0.startAt) <= Self.grace }
        let missed = ready.filter { now.timeIntervalSince($0.startAt) > Self.grace }
        items.removeAll { $0.startAt <= now }
        return (due, missed)
    }

    public static func decodeOrEmpty(_ data: Data) -> TripSchedule {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(TripSchedule.self, from: data)) ?? TripSchedule()
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }
}
