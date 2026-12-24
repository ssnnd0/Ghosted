// Running totals for one drive: top and average moving speed. The Drive screen records each
// speed update and shows the summary when the trip ends.

import Foundation

public struct TripStats: Equatable, Sendable {
    /// Below this the vehicle counts as stopped and does not drag the average down.
    public static let movingThreshold: Double = 0.5   // m/s

    public private(set) var topSpeed: Double = 0      // m/s
    private var movingSum: Double = 0
    private var movingCount: Int = 0

    public init() {}

    public mutating func record(speed: Double) {
        guard speed.isFinite, speed >= Self.movingThreshold else { return }
        topSpeed = max(topSpeed, speed)
        movingSum += speed
        movingCount += 1
    }

    /// Mean of the moving samples, or 0 when the vehicle never moved.
    public var averageSpeed: Double { movingCount == 0 ? 0 : movingSum / Double(movingCount) }

    public var hasData: Bool { movingCount > 0 }
}
