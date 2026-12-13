// GPX import/export.
//
// Every location changer people actually compare against (AnyTo, MockGo, Dr.Fone, iAnyGo)
// reads and writes GPX, so routes planned elsewhere can be driven here and routes planned
// here can be taken out. Foundation-only on purpose: `XMLParser` lives in FoundationXML on
// Linux, so this uses a small tag scanner instead and stays portable.

import Foundation

public enum GPXError: Error, Equatable, Sendable, CustomStringConvertible {
    case noPoints
    case invalidPoint(index: Int)

    public var description: String {
        switch self {
        case .noPoints:
            return "No track, route or waypoints found in that GPX file."
        case .invalidPoint(let index):
            return "Point \(index + 1) has a missing or out-of-range lat/lon."
        }
    }
}

public enum GPX {
    /// Serialises a path as a single-segment GPX 1.1 track.
    public static func export(name: String, points: [Coordinate]) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<gpx version=\"1.1\" creator=\"Ghosted\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
        out += "  <trk>\n    <name>\(escape(name))</name>\n    <trkseg>\n"
        for p in points {
            out += String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"/>\n", p.latitude, p.longitude)
        }
        out += "    </trkseg>\n  </trk>\n</gpx>\n"
        return out
    }

    /// Reads the points of a GPX document in drive order.
    ///
    /// Track points win over route points, which win over bare waypoints: a file that has a
    /// recorded track *and* a few waypoints is describing the track.
    public static func parse(_ text: String) throws -> [Coordinate] {
        for tag in ["trkpt", "rtept", "wpt"] {
            let found = try points(tagged: tag, in: text)
            if !found.isEmpty { return found }
        }
        throw GPXError.noPoints
    }

    // MARK: - Scanner

    private static func points(tagged tag: String, in text: String) throws -> [Coordinate] {
        var result: [Coordinate] = []
        var search = text.startIndex..<text.endIndex
        let open = "<" + tag

        while let hit = text.range(of: open, range: search) {
            let after = hit.upperBound
            guard after < text.endIndex else { break }

            // `<trkpt` must end the tag name, so `<trkptx` and `<wptfoo` are not matches.
            let next = text[after]
            guard next.isWhitespace || next == ">" || next == "/" else {
                search = after..<text.endIndex
                continue
            }
            guard let close = text.range(of: ">", range: after..<text.endIndex) else { break }

            let attrs = text[after..<close.lowerBound]
            guard let lat = attribute("lat", in: attrs),
                  let lon = attribute("lon", in: attrs),
                  (-90...90).contains(lat), (-180...180).contains(lon) else {
                throw GPXError.invalidPoint(index: result.count)
            }
            result.append(Coordinate(latitude: lat, longitude: lon))
            search = close.upperBound..<text.endIndex
        }
        return result
    }

    /// Value of `name="…"` or `name='…'` inside one tag's attribute text.
    private static func attribute(_ name: String, in attrs: Substring) -> Double? {
        var rest = attrs
        while let hit = rest.range(of: name) {
            let startsWord = hit.lowerBound == rest.startIndex
                || rest[rest.index(before: hit.lowerBound)].isWhitespace
            var i = hit.upperBound
            while i < rest.endIndex, rest[i].isWhitespace { i = rest.index(after: i) }

            if startsWord, i < rest.endIndex, rest[i] == "=" {
                i = rest.index(after: i)
                while i < rest.endIndex, rest[i].isWhitespace { i = rest.index(after: i) }
                guard i < rest.endIndex, rest[i] == "\"" || rest[i] == "'" else { return nil }
                let quote = rest[i]
                let start = rest.index(after: i)
                guard let end = rest[start...].firstIndex(of: quote) else { return nil }
                return Double(rest[start..<end].trimmingCharacters(in: .whitespaces))
            }
            rest = rest[hit.upperBound...]
        }
        return nil
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
