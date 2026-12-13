// Saved single locations ("favourites"). `RouteLibrary` keeps whole routes; this keeps the
// one-tap places people jump between. A plain value type: the caller decides where the bytes
// live, so there is no file handling to get wrong here.

import Foundation

public struct SavedLocation: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var coordinate: Coordinate
    public var createdAt: Date
    public var notes: String

    public init(id: UUID = UUID(), name: String, coordinate: Coordinate,
                createdAt: Date = Date(), notes: String = "") {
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
