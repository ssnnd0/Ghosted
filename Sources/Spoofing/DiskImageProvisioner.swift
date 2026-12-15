// Makes sure the developer disk image files are on the phone, downloading them if they are not.
//
// Nobody should have to find, copy or import these files. The connection flow calls this right
// before it mounts the image, so the first "Connect" quietly fetches them (about 17 MB).
// Each file is checked against the SHA-256 pinned in `DiskImageSource` and only moved into place
// once all three have passed, so a failed or tampered download never leaves a half-set behind.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GhostedCore

struct DiskImageProvisionError: LocalizedError {
    let errorDescription: String?
}

enum DiskImageProvisioner {
    /// True when all three files are already in `directory`.
    static func isInstalled(at directory: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return DiskImageFolderCheck.missing(from: names).isEmpty
    }

    /// Downloads and installs the files unless they are already there.
    /// - Parameter progress: called with a 0...1 fraction and a short status line.
    static func ensureInstalled(at directory: URL,
                                progress: (@Sendable (Double, String) -> Void)? = nil) async throws {
        if isInstalled(at: directory) { return }

        let fm = FileManager.default
        let files = DiskImageSource.files
        let total = Double(DiskImageSource.totalBytes)
        var done = 0.0
        let staging = directory.deletingLastPathComponent().appendingPathComponent("ddi-staging")
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for file in files {
            progress?(done / total, "Downloading \(file.name)…")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: URLRequest(url: file.url))
            } catch {
                throw DiskImageProvisionError(errorDescription:
                    "Couldn't download the developer disk image (\(error.localizedDescription)). "
                    + "Check your internet connection.")
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw DiskImageProvisionError(errorDescription:
                    "The download server answered \(http.statusCode) for \(file.name).")
            }
            let staged = staging.appendingPathComponent(file.name)
            try data.write(to: staged)
            if let digest = try FileDigest.sha256Hex(of: staged), digest != file.sha256 {
                throw DiskImageProvisionError(errorDescription: DiskImageSource.mismatchMessage)
            }
            done += Double(file.bytes)
        }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in DiskImageFolderCheck.requiredFiles {
            let target = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: staging.appendingPathComponent(name), to: target)
        }
        progress?(1, "Disk image ready")
    }
}
