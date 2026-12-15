// Cameras the user reports from the map. They are kept on the phone only (no account, no
// upload) and merged into the camera index, so avoidance and alerts honour them right away.

import Foundation

public struct ReportedCamera: Identifiable, Equatable, Sendable, Codable {
    /// Negative, so it can never collide with an OpenStreetMap node id from an import.
    public var id: Int64
    public var latitude: Double
    public var longitude: Double
    /// Degrees clockwise from north that the camera faces, if known.
    public var direction: Double?
    public var note: String
    public var reportedAt: Date

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
    public var node: CameraNode {
        CameraNode(id: id, latitude: latitude, longitude: longitude, direction: direction)
    }
}

public struct CameraReports: Sendable, Equatable, Codable {
    public private(set) var items: [ReportedCamera] = []

    /// Reports closer than this to an existing camera are treated as the same camera.
    public static let duplicateRadius: Double = 15
    public static let maxNoteLength = 200

    public init() {}

    public enum AddError: Error, Equatable, LocalizedError {
        case invalidCoordinate
        case duplicate
        public var errorDescription: String? {
            switch self {
            case .invalidCoordinate: return "That isn't a valid map position."
            case .duplicate: return "A camera is already marked within 15 m of that spot."
            }
        }
    }

    /// Adds a report. `existing` is the current camera index, used to refuse a duplicate.
    @discardableResult
    public mutating func add(at coordinate: Coordinate, direction: Double? = nil, note: String = "",
                             existing: CameraQuadtree? = nil, now: Date = Date()) throws -> ReportedCamera {
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite,
              abs(coordinate.latitude) <= 90, abs(coordinate.longitude) <= 180 else {
            throw AddError.invalidCoordinate
        }
        if let existing, !existing.query(near: coordinate, radius: Self.duplicateRadius).isEmpty {
            throw AddError.duplicate
        }
        if items.contains(where: { Geo.haversine($0.coordinate, coordinate) <= Self.duplicateRadius }) {
            throw AddError.duplicate
        }
        var bearing: Double?
        if let direction, direction.isFinite {
            let r = direction.truncatingRemainder(dividingBy: 360)
            bearing = r < 0 ? r + 360 : r
        }
        let next = (items.map(\.id).min() ?? 0) - 1
        let report = ReportedCamera(id: min(next, -1), latitude: coordinate.latitude,
                                    longitude: coordinate.longitude, direction: bearing,
                                    note: String(note.trimmingCharacters(in: .whitespacesAndNewlines)
                                        .prefix(Self.maxNoteLength)),
                                    reportedAt: now)
        items.append(report)
        return report
    }

    public mutating func remove(id: Int64) { items.removeAll { $0.id == id } }

    /// Adds every report to `index` (a no-op for an empty list).
    public func merge(into index: CameraQuadtree) {
        for item in items { index.insert(item.node) }
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    /// An unreadable file yields an empty list rather than an error, so a damaged report file
    /// cannot stop the app from starting.
    public static func decode(_ data: Data) -> CameraReports {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(CameraReports.self, from: data)) ?? CameraReports()
    }
}
