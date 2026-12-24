// Where the person went recently, newest first, so the home sheet can offer it again. A plain
// value type like `LocationBook`: the app layer owns the storage.

import Foundation

public struct RecentPlace: Equatable, Sendable, Codable {
    public var name: String
    public var coordinate: Coordinate
    public var usedAt: Date
}

public struct RecentPlaces: Equatable, Sendable, Codable {
    public private(set) var items: [RecentPlace] = []

    public static let maxItems = 8
    /// A new destination this close to an old one replaces it instead of adding a near-duplicate.
    public static let sameSpotMeters = 40.0

    public init() {}

    /// Remembers a destination. Blank names and bare coordinates are skipped, since they say
    /// nothing a person would recognise in a list.
    public mutating func record(name: String, coordinate: Coordinate, now: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, CoordinateInput.parseIfValid(trimmed) == nil,
              coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return }
        items.removeAll { Geo.haversine($0.coordinate, coordinate) < Self.sameSpotMeters }
        items.insert(RecentPlace(name: String(trimmed.prefix(80)), coordinate: coordinate, usedAt: now), at: 0)
        if items.count > Self.maxItems { items.removeLast(items.count - Self.maxItems) }
    }

    public mutating func clear() { items.removeAll() }

    /// An empty or corrupt file gives an empty list rather than an error.
    public static func decodeOrEmpty(_ data: Data) -> RecentPlaces {
        (try? JSONDecoder().decode(RecentPlaces.self, from: data)) ?? RecentPlaces()
    }
}
