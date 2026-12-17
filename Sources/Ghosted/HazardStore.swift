// Downloads cameras and toll points from OpenStreetMap and keeps them on the phone. iOS-only.
//
// The map is cut into 0.25° tiles. A tile is fetched once, kept in Caches as JSON, and fetched
// again after a week. Nothing here blocks the app: a failed download just leaves that tile
// empty until the next try, and routing carries on with what it has.

#if os(iOS)
import Foundation
import GhostedCore

struct HazardStore: Sendable {
    static let maxAge: TimeInterval = 7 * 24 * 3600

    let directory: URL
    let transport: any HTTPTransport

    private struct Entry: Codable {
        var fetchedAt: Date
        var records: [HazardRecord]
    }

    static func makeDefault() -> HazardStore {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // Overpass answers a dense city tile slowly, so this waits longer than routing does.
        return HazardStore(directory: caches.appendingPathComponent("hazards", isDirectory: true),
                           transport: URLSessionTransport.makeDefault(timeout: 45))
    }

    private func file(_ tile: HazardTile) -> URL { directory.appendingPathComponent("\(tile.id).json") }

    private func entry(_ tile: HazardTile) -> Entry? {
        guard let data = try? Data(contentsOf: file(tile)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    /// True when the tile has never been fetched or is older than a week.
    func needsFetch(_ tile: HazardTile, now: Date = Date()) -> Bool {
        guard let entry = entry(tile) else { return true }
        return now.timeIntervalSince(entry.fetchedAt) > Self.maxAge
    }

    /// Every point in every cached tile, stale or not.
    func allRecords() -> [HazardRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.flatMap { url -> [HazardRecord] in
            guard let data = try? Data(contentsOf: url),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return [] }
            return entry.records
        }
    }

    struct Outcome: Sendable {
        var fetched: [HazardTile] = []
        var failed: [HazardTile] = []
        var firstError: String?
    }

    /// Downloads the tiles, one at a time (busy answers are retried with a pause). Cancelling the task stops it between requests.
    func fetch(_ tiles: [HazardTile], retryBusy: Bool = true) async -> Outcome {
        var outcome = Outcome()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pending = tiles[...]
        while !pending.isEmpty, !Task.isCancelled {
            // One at a time: Overpass limits each address to a couple of slots, and parallel
            // requests are what earned the HTTP 429.
            let batch = Array(pending.prefix(1))
            pending = pending.dropFirst(1)
            await withTaskGroup(of: (HazardTile, Result<[HazardRecord], Error>).self) { group in
                for tile in batch {
                    group.addTask {
                        do { return (tile, .success(try await HazardOverpass.fetch(tile.rect, via: transport, maxAttempts: retryBusy ? 4 : 1))) }
                        catch { return (tile, .failure(error)) }
                    }
                }
                for await (tile, result) in group {
                    switch result {
                    case .success(let records):
                        let entry = Entry(fetchedAt: Date(), records: records)
                        if let data = try? JSONEncoder().encode(entry),
                           (try? data.write(to: file(tile), options: .atomic)) != nil {
                            outcome.fetched.append(tile)
                        } else {
                            outcome.failed.append(tile)
                        }
                    case .failure(let error):
                        // Cut off by the caller's deadline: not the tile's fault, so no back-off.
                        if Task.isCancelled { continue }
                        outcome.failed.append(tile)
                        outcome.firstError = outcome.firstError ?? DownloadRetry.friendly(error)
                    }
                }
            }
        }
        return outcome
    }

    /// Runs `fetch` but gives up after `seconds`, keeping whatever finished. Planning must never
    /// wait a minute for a map download.
    /// `retryBusy` false skips the pauses, for callers whose deadline is shorter than one.
    func fetch(_ tiles: [HazardTile], within seconds: TimeInterval, retryBusy: Bool = true) async -> Outcome {
        let task = Task { await fetch(tiles, retryBusy: retryBusy) }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            task.cancel()
        }
        let outcome = await task.value
        timer.cancel()
        return outcome
    }
}
#endif
