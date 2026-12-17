import XCTest
@testable import GhostedCore

final class CarModelStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("carstore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func file(_ name: String, bytes: Int = 8) throws -> URL {
        let url = root.appendingPathComponent("incoming-\(name)")
        try Data(repeating: 1, count: bytes).write(to: url)
        // Keep the real name by moving into its own folder.
        let dir = root.appendingPathComponent("src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let named = dir.appendingPathComponent(name)
        try FileManager.default.moveItem(at: url, to: named)
        return named
    }

    private func store() -> CarModelStore { CarModelStore(directory: root.appendingPathComponent("CarModels")) }

    func testImportCopiesAndLists() throws {
        let s = store()
        XCTAssertEqual(s.list(), [])
        let name = try s.importFile(at: file("Racer.usdz"))
        XCTAssertEqual(name, "Racer.usdz")
        XCTAssertEqual(s.list(), ["Racer.usdz"])
        XCTAssertNotNil(s.url(for: name))
    }

    func testClashKeepsBothFiles() throws {
        let s = store()
        let a = try s.importFile(at: file("car.usdz"))
        let b = try s.importFile(at: file("car.usdz"))
        let c = try s.importFile(at: file("car.usdz"))
        XCTAssertEqual([a, b, c], ["car.usdz", "car 2.usdz", "car 3.usdz"])
    }

    func testRejectsOtherTypes() throws {
        XCTAssertThrowsError(try store().importFile(at: file("photo.png"))) {
            XCTAssertEqual($0 as? CarModelStoreError, .unsupportedType("png"))
        }
    }

    func testRejectsHugeFiles() throws {
        XCTAssertThrowsError(try store().importFile(at: file("big.usdz", bytes: CarModelStore.maxBytes + 1))) {
            guard case .tooLarge = $0 as? CarModelStoreError else { return XCTFail("\($0)") }
        }
    }

    func testRemoveAndLookupStayInsideTheFolder() throws {
        let s = store()
        let name = try s.importFile(at: file("x.scn"))
        XCTAssertNil(s.url(for: "../../etc/passwd.scn"))
        s.remove(name)
        XCTAssertEqual(s.list(), [])
        XCTAssertNil(s.url(for: name))
    }

    func testErrorsExplainThemselves() {
        XCTAssertTrue(CarModelStoreError.unsupportedType("png").errorDescription!.contains(".usdz"))
        XCTAssertTrue(CarModelStoreError.tooLarge(megabytes: 90).errorDescription!.contains("90 MB"))
    }
}
