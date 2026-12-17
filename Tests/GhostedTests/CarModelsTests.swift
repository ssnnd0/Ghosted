import XCTest
@testable import GhostedCore

final class CarModelsTests: XCTestCase {
    private func area(_ p: [CarPoint]) -> Double {
        var sum = 0.0
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2
    }

    func testEveryStyleHasAUniqueNameAndStorageKey() {
        XCTAssertEqual(Set(CarModel.allCases.map(\.displayName)).count, CarModel.allCases.count)
        XCTAssertEqual(Set(CarModel.allCases.map(\.rawValue)).count, CarModel.allCases.count)
        XCTAssertGreaterThanOrEqual(CarModel.allCases.count, 5)
    }

    func testShapesAreRealPolygonsInsideTheirBoundingBox() {
        for model in CarModel.allCases {
            let s = model.spec
            for outline in [s.body, s.cabin] {
                XCTAssertGreaterThanOrEqual(outline.count, 4, model.displayName)
                XCTAssertGreaterThan(area(outline), 0.3, model.displayName)
                for p in outline {
                    XCTAssertTrue((0...s.length).contains(p.x), "\(model.displayName) x \(p.x)")
                    XCTAssertTrue((0...s.height).contains(p.y), "\(model.displayName) y \(p.y)")
                }
            }
            XCTAssertEqual(s.roofHeight, s.height, accuracy: 0.001, model.displayName)
        }
    }

    func testCabinStandsOnTheBodyAndHasAFlatRoof() {
        for model in CarModel.allCases {
            let s = model.spec
            let cabinBase = s.cabin.map(\.y).min()!
            XCTAssertLessThanOrEqual(cabinBase, s.beltHeight, "\(model.displayName) floats above its body")
            XCTAssertGreaterThan(s.roofSpan.upperBound - s.roofSpan.lowerBound, 0.5, model.displayName)
        }
    }

    func testWheelsSitBetweenTheBumpers() {
        for model in CarModel.allCases {
            let s = model.spec
            XCTAssertGreaterThan(s.rearAxle, s.wheelRadius)
            XCTAssertLessThan(s.frontAxle, s.length - s.wheelRadius)
            XCTAssertGreaterThan(s.frontAxle - s.rearAxle, 2 * s.wheelRadius * 2)
        }
    }

    func testOnlyThePickupHasABed() {
        XCTAssertEqual(CarModel.allCases.filter { $0.spec.bed != nil }, [.pickup])
        let bed = CarModel.pickup.spec.bed!
        XCTAssertLessThanOrEqual(bed.upperBound, CarModel.pickup.spec.cabin.map(\.x).min()!)
    }

    func testStylesAreVisiblyDifferent() {
        let lengths = Set(CarModel.allCases.map { $0.spec.length })
        XCTAssertEqual(lengths.count, CarModel.allCases.count)
        XCTAssertGreaterThan(CarModel.van.spec.height, CarModel.coupe.spec.height + 0.5)
    }

    func testChoiceRoundTrips() {
        for model in CarModel.allCases {
            XCTAssertEqual(CarChoice(rawValue: CarChoice.builtIn(model).rawValue), .builtIn(model))
        }
        let custom = CarChoice.custom(fileName: "my-car.usdz")
        XCTAssertEqual(CarChoice(rawValue: custom.rawValue), custom)
        XCTAssertEqual(custom.displayName, "my-car")
    }

    func testBadStoredValuesAreRejected() {
        XCTAssertNil(CarChoice(rawValue: "spaceship"))
        XCTAssertNil(CarChoice(rawValue: "custom:"))
        XCTAssertNil(CarChoice(rawValue: "custom:notes.txt"))
        XCTAssertNil(CarChoice(rawValue: ""))
    }

    func testCustomFileNamesCannotEscapeTheModelsFolder() {
        XCTAssertEqual(CarChoice.safeFileName("../../etc/car.usdz"), "car.usdz")
        XCTAssertEqual(CarChoice.safeFileName(".."), "")
        XCTAssertEqual(CarChoice(rawValue: "custom:../secret.usdz"), .custom(fileName: "secret.usdz"))
        XCTAssertNil(CarChoice(rawValue: "custom:.."))
    }

    func testSupportedExtensionsIgnoreCase() {
        XCTAssertTrue(CarChoice.isSupportedModelFile("Car.USDZ"))
        XCTAssertTrue(CarChoice.isSupportedModelFile("a.scn"))
        XCTAssertFalse(CarChoice.isSupportedModelFile("a.png"))
        XCTAssertFalse(CarChoice.isSupportedModelFile(""))
    }
}
