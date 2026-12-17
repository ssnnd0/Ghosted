// The folder of 3D car files the person imported. Portable (Foundation only) so the rules —
// what is accepted, how name clashes are settled, that nothing escapes the folder — are tested
// off-device. The app points it at Application Support/CarModels.

import Foundation

public enum CarModelStoreError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedType(String)
    case tooLarge(megabytes: Int)
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .unsupportedType(let ext):
            let kind = ext.isEmpty ? "That file has no type." : "“.\(ext)” files can't be used."
            return "\(kind) Choose a 3D model in one of these formats: " +
                CarChoice.supportedExtensions.map { ".\($0)" }.joined(separator: ", ") + "."
        case .tooLarge(let mb):
            return "That model is \(mb) MB. Models over \(CarModelStore.maxBytes / 1_000_000) MB would slow the map down."
        case .unreadable:
            return "The file couldn't be read."
        }
    }
}

public struct CarModelStore: Sendable {
    /// Big enough for a detailed car, small enough that two copies on the map stay smooth.
    public static let maxBytes = 60_000_000

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Imported files, by name.
    public func list() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { CarChoice.isSupportedModelFile($0) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func url(for fileName: String) -> URL? {
        let safe = CarChoice.safeFileName(fileName)
        guard CarChoice.isSupportedModelFile(safe) else { return nil }
        let url = directory.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies `source` in and returns the stored name. A clash keeps both: "car.usdz", "car 2.usdz".
    @discardableResult
    public func importFile(at source: URL) throws -> String {
        let ext = source.pathExtension.lowercased()
        guard CarChoice.supportedExtensions.contains(ext) else { throw CarModelStoreError.unsupportedType(ext) }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        guard let size = attributes?[.size] as? NSNumber else { throw CarModelStoreError.unreadable }
        guard size.intValue <= Self.maxBytes else { throw CarModelStoreError.tooLarge(megabytes: size.intValue / 1_000_000) }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = CarChoice.safeFileName(source.lastPathComponent)
        let base = (original as NSString).deletingPathExtension
        var name = original
        var n = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = "\(base) \(n).\(ext)"
            n += 1
        }
        try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(name))
        return name
    }

    public func remove(_ fileName: String) {
        guard let url = url(for: fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
