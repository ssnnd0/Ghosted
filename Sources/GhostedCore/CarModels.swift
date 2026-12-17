// The cars that can stand in for the phone's position on the Drive map, and which one is chosen.
//
// Portable and Foundation-only. The shapes are plain numbers (side profiles in metres), drawn
// into 3D by the app layer (`Sources/Ghosted/CarScene.swift`), so what makes a sedan different
// from a van is testable here without SceneKit. Every shape is original: generic body styles,
// no manufacturer's design, name or badge.

import Foundation

/// A point on a car's side profile. `x` runs from the rear bumper (0) to the front bumper
/// (the car's length); `y` is the height above the road. Both in metres.
public struct CarPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// The dimensions and silhouettes of one body style.
public struct CarSpec: Equatable, Sendable {
    public let length: Double
    public let width: Double
    public let height: Double
    /// Lower body, from the sills to the bonnet and boot line. Closed implicitly.
    public let body: [CarPoint]
    /// Glasshouse, standing on the body. Closed implicitly.
    public let cabin: [CarPoint]
    public let wheelRadius: Double
    /// Distance from the rear bumper to the rear and front axle.
    public let rearAxle: Double
    public let frontAxle: Double
    /// Open load bed behind the cab, if any (pickup): x range along the body.
    public let bed: ClosedRange<Double>?

    /// The flat top of the glasshouse: where the painted roof panel goes.
    public var roofSpan: ClosedRange<Double> {
        let top = cabin.map(\.y).max() ?? 0
        let xs = cabin.filter { abs($0.y - top) < 0.001 }.map(\.x)
        return (xs.min() ?? 0)...(xs.max() ?? 0)
    }

    /// Height of the roof panel.
    public var roofHeight: Double { cabin.map(\.y).max() ?? height }

    /// Where the body's top edge sits at its flattest, used to seat the lamps.
    public var beltHeight: Double { body.map(\.y).max() ?? 0 }
}

/// A built-in body style.
public enum CarModel: String, CaseIterable, Sendable {
    case sedan, hatchback, suv, pickup, coupe, van

    public var displayName: String {
        switch self {
        case .sedan: return "Sedan"
        case .hatchback: return "Hatchback"
        case .suv: return "SUV"
        case .pickup: return "Pickup"
        case .coupe: return "Sports coupe"
        case .van: return "Van"
        }
    }

    public var detail: String {
        switch self {
        case .sedan: return "Four doors and a separate boot."
        case .hatchback: return "Short, with a sloping tailgate."
        case .suv: return "Tall and boxy, with room to spare."
        case .pickup: return "Crew cab with an open bed."
        case .coupe: return "Low, wide and fast-looking."
        case .van: return "Tall panel van."
        }
    }

    /// SF Symbol for the list row.
    public var symbol: String {
        switch self {
        case .sedan, .hatchback: return "car.side.fill"
        case .suv: return "suv.side.fill"
        case .pickup: return "truck.pickup.side.fill"
        case .coupe: return "car.fill"
        case .van: return "van.side.fill"
        }
    }

    public var spec: CarSpec {
        switch self {
        case .sedan:
            return CarSpec(
                length: 4.7, width: 1.84, height: 1.44,
                body: pts([(0.15, 0.28), (0, 0.45), (0, 0.88), (0.25, 0.98), (1.2, 1.0), (3.25, 1.0),
                           (4.2, 0.93), (4.62, 0.78), (4.7, 0.55), (4.55, 0.28)]),
                cabin: pts([(1.1, 0.95), (1.8, 1.44), (2.95, 1.44), (3.5, 0.95)]),
                wheelRadius: 0.34, rearAxle: 0.95, frontAxle: 3.5, bed: nil)
        case .hatchback:
            return CarSpec(
                length: 4.0, width: 1.76, height: 1.5,
                body: pts([(0.12, 0.28), (0, 0.45), (0, 0.92), (0.2, 1.0), (2.7, 1.0),
                           (3.5, 0.92), (3.9, 0.78), (4.0, 0.55), (3.88, 0.28)]),
                cabin: pts([(0.15, 0.95), (0.85, 1.5), (2.3, 1.5), (2.95, 0.95)]),
                wheelRadius: 0.32, rearAxle: 0.85, frontAxle: 3.0, bed: nil)
        case .suv:
            return CarSpec(
                length: 4.8, width: 1.95, height: 1.75,
                body: pts([(0.15, 0.32), (0, 0.5), (0, 1.05), (0.2, 1.12), (3.4, 1.12),
                           (4.3, 1.05), (4.72, 0.9), (4.8, 0.62), (4.65, 0.32)]),
                cabin: pts([(0.1, 1.05), (0.25, 1.75), (3.0, 1.75), (3.6, 1.1)]),
                wheelRadius: 0.39, rearAxle: 1.0, frontAxle: 3.6, bed: nil)
        case .pickup:
            return CarSpec(
                length: 5.3, width: 2.0, height: 1.72,
                body: pts([(0.15, 0.34), (0, 0.5), (0, 1.08), (0.15, 1.12), (3.2, 1.12), (4.5, 1.05),
                           (5.15, 0.95), (5.3, 0.65), (5.15, 0.34)]),
                cabin: pts([(2.55, 1.05), (2.8, 1.72), (3.75, 1.72), (4.3, 1.08)]),
                wheelRadius: 0.4, rearAxle: 1.1, frontAxle: 4.0, bed: 0.12...2.5)
        case .coupe:
            return CarSpec(
                length: 4.4, width: 1.9, height: 1.27,
                body: pts([(0.12, 0.22), (0, 0.38), (0, 0.76), (0.25, 0.86), (1.4, 0.9), (3.4, 0.88),
                           (4.1, 0.76), (4.35, 0.58), (4.4, 0.42), (4.28, 0.22)]),
                cabin: pts([(1.3, 0.84), (2.0, 1.27), (2.9, 1.27), (3.55, 0.84)]),
                wheelRadius: 0.34, rearAxle: 0.95, frontAxle: 3.35, bed: nil)
        case .van:
            return CarSpec(
                length: 5.1, width: 1.95, height: 2.0,
                body: pts([(0.15, 0.32), (0, 0.5), (0, 1.1), (0.1, 1.15), (4.25, 1.15),
                           (4.8, 0.95), (5.05, 0.72), (5.1, 0.52), (4.98, 0.32)]),
                cabin: pts([(0.05, 1.1), (0.1, 2.0), (3.7, 2.0), (4.35, 1.15)]),
                wheelRadius: 0.38, rearAxle: 1.0, frontAxle: 3.8, bed: nil)
        }
    }

    private func pts(_ raw: [(Double, Double)]) -> [CarPoint] { raw.map { CarPoint($0.0, $0.1) } }
}

/// Which car the person picked: one of the built-in styles, or a 3D file they imported.
public enum CarChoice: Equatable, Sendable {
    case builtIn(CarModel)
    /// A file name inside the app's imported-models folder.
    case custom(fileName: String)

    public static let `default` = CarChoice.builtIn(.sedan)

    /// File types SceneKit can load.
    public static let supportedExtensions: [String] = ["usdz", "scn", "dae", "obj"]

    private static let customPrefix = "custom:"

    /// Stored form, for UserDefaults.
    public var rawValue: String {
        switch self {
        case .builtIn(let model): return model.rawValue
        case .custom(let name): return Self.customPrefix + name
        }
    }

    public init?(rawValue: String) {
        if rawValue.hasPrefix(Self.customPrefix) {
            let name = Self.safeFileName(String(rawValue.dropFirst(Self.customPrefix.count)))
            guard Self.isSupportedModelFile(name) else { return nil }
            self = .custom(fileName: name)
        } else if let model = CarModel(rawValue: rawValue) {
            self = .builtIn(model)
        } else {
            return nil
        }
    }

    public var displayName: String {
        switch self {
        case .builtIn(let model): return model.displayName
        case .custom(let name): return Self.title(forFile: name)
        }
    }

    public static func isSupportedModelFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !name.isEmpty && supportedExtensions.contains(ext)
    }

    /// The last path component, with anything that could climb out of the models folder removed.
    public static func safeFileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let cleaned = last.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "\\", with: "")
        return cleaned == ".." || cleaned == "." ? "" : cleaned
    }

    /// "my-car.usdz" reads as "my-car".
    public static func title(forFile name: String) -> String {
        (name as NSString).deletingPathExtension
    }
}
