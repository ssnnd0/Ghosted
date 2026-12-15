import Testing
import Foundation
@testable import GhostedCore

@Suite("Setup imports")
struct SetupImportsTests {

    private func plist(_ keys: [String], binary: Bool = false) throws -> Data {
        var dict = [String: Any]()
        for k in keys { dict[k] = "x" }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: binary ? .binary : .xml, options: 0)
    }

    @Test("A complete pairing record passes, XML or binary")
    func valid() throws {
        try PairingFileCheck.validate(plist(PairingFileCheck.requiredKeys))
        try PairingFileCheck.validate(plist(PairingFileCheck.requiredKeys, binary: true))
    }

    @Test("Random bytes are not a pairing file")
    func notPlist() {
        #expect(throws: PairingFileCheck.Problem.notAPropertyList) {
            try PairingFileCheck.validate(Data("hello".utf8))
        }
    }

    @Test("A plist missing keys names them")
    func missing() throws {
        let data = try plist(["HostID", "SystemBUID"])
        do {
            try PairingFileCheck.validate(data)
            Issue.record("accepted an incomplete record")
        } catch let PairingFileCheck.Problem.missingKeys(keys) {
            #expect(keys.contains("HostPrivateKey") && !keys.contains("HostID"))
        }
    }

    @Test("A property list that is an array is rejected")
    func array() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["a"], format: .xml, options: 0)
        #expect(throws: PairingFileCheck.Problem.notAPropertyList) { try PairingFileCheck.validate(data) }
    }

    @Test("Disk image folder needs all three files")
    func ddi() {
        #expect(DiskImageFolderCheck.missing(from: ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache", "x"]).isEmpty)
        #expect(DiskImageFolderCheck.missing(from: ["Image.dmg"]) == ["BuildManifest.plist", "Image.dmg.trustcache"])
        #expect(DiskImageFolderCheck.message(forMissing: []) == nil)
        #expect(DiskImageFolderCheck.message(forMissing: ["Image.dmg"])?.contains("Image.dmg") == true)
    }
}

final class DiskImageSourceTests: XCTestCase {
    func testSourceCoversExactlyTheRequiredFiles() {
        XCTAssertEqual(Set(DiskImageSource.files.map(\.name)), Set(DiskImageFolderCheck.requiredFiles))
        for file in DiskImageSource.files {
            XCTAssertEqual(file.url.scheme, "https")
            XCTAssertEqual(file.sha256.count, 64)
            XCTAssertGreaterThan(file.bytes, 0)
        }
    }

    #if canImport(CryptoKit)
    func testDigestMatchesKnownValue() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("digest-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try FileDigest.sha256Hex(of: url),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    #endif
}
