// Saved single locations ("favourites"). `RouteLibrary` keeps whole routes; this keeps the
// one-tap places people jump between. A plain value type: the caller decides where the bytes
// live, so there is no file handling to get wrong here.

import Foundation

/// What a pin stands for. Drives its icon and colour; Home and Work are single, named places.
public enum PinKind: String, CaseIterable, Sendable, Codable {
    case pin, home, work, favourite, food, nature

    public var title: String {
        switch self {
        case .pin: return "Pin"
        case .home: return "Home"
        case .work: return "Work"
        case .favourite: return "Favourite"
        case .food: return "Food & drink"
        case .nature: return "Outdoors"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .pin: return "mappin"
        case .home: return "house.fill"
        case .work: return "briefcase.fill"
        case .favourite: return "star.fill"
        case .food: return "fork.knife"
        case .nature: return "leaf.fill"
        }
    }
}

public struct SavedLocation: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var coordinate: Coordinate
    public var createdAt: Date
    public var notes: String
    /// Optional so a book saved before pins had kinds still loads (as plain pins).
    public var kind: PinKind?

    public var resolvedKind: PinKind { kind ?? .pin }

    public init(id: UUID = UUID(), name: String, coordinate: Coordinate,
                createdAt: Date = Date(), notes: String = "", kind: PinKind? = nil) {
        self.kind = kind
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.createdAt = createdAt
        self.notes = notes
    }
}

public struct LocationBook: Equatable, Sendable, Codable {
    public private(set) var items: [SavedLocation]

    public init(items: [SavedLocation] = []) { self.items = items }

    /// Adds a location, or replaces the one with the same name (case-insensitive). A replaced
    /// entry keeps its original id and creation date so a selected row stays selected.
    public mutating func upsert(_ location: SavedLocation) {
        let key = location.name.trimmingCharacters(in: .whitespaces).lowercased()
        if let i = items.firstIndex(where: {
            $0.name.trimmingCharacters(in: .whitespaces).lowercased() == key
        }) {
            var updated = location
            updated.id = items[i].id
            updated.createdAt = items[i].createdAt
            items[i] = updated
        } else {
            items.append(location)
        }
    }

    @discardableResult
    public mutating func remove(named name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        let before = items.count
        items.removeAll { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == key }
        return items.count != before
    }

    @discardableResult
    public mutating func remove(id: UUID) -> Bool {
        let before = items.count
        items.removeAll { $0.id == id }
        return items.count != before
    }

    /// The first pin of `kind`, for the single Home and Work slots.
    public func first(of kind: PinKind) -> SavedLocation? {
        items.first { $0.resolvedKind == kind }
    }

    /// Pins sorted nearest first from `point`, for a "Nearby" list.
    public func nearest(to point: Coordinate, limit: Int = .max) -> [SavedLocation] {
        Array(items.sorted { Geo.haversine(point, $0.coordinate) < Geo.haversine(point, $1.coordinate) }
            .prefix(limit))
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// An empty or corrupt file gives an empty book rather than an error: a favourites list is
    /// never worth blocking the app from starting.
    public static func decodeOrEmpty(_ data: Data) -> LocationBook {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LocationBook.self, from: data)) ?? LocationBook()
    }
}
