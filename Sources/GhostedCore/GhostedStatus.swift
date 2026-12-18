import Foundation

/// What the Home Screen widget, the Lock Screen and the Dynamic Island say about Ghosted.
///
/// This is the one value the app publishes and the widget extension reads, so it is plain
/// Foundation, `Codable`, and free of any UI framework. `StabilityTracker` decides the stability
/// part; `GhostedStatusStore` moves the value between the two processes.
public struct GhostedStatus: Codable, Hashable, Sendable {
    public enum Run: String, Codable, Sendable {
        /// Nothing is simulated. The phone reports its real location.
        case off
        /// Bringing the connection up: tunnel, pairing, disk image, location channel.
        case starting
        /// The channel is open but no fake location is being sent. The phone still reports its real position.
        case ready
        /// The channel is open and a simulated location is being sent.
        case running
        /// The connection dropped and Ghosted is putting it back.
        case recovering
        /// It stopped and needs the person (bad pairing file, tunnel gone, device refused).
        case blocked
    }

    public enum Stability: String, Codable, Sendable {
        /// Not running, or not running long enough to say.
        case unknown
        /// No drops lately.
        case steady
        /// One or two drops in the last ten minutes, each repaired.
        case shaky
        /// Several drops lately, or the connection is down.
        case unstable
    }

    public var run: Run
    public var stability: Stability
    /// `LocationMode.rawValue` of the mode in use, if any.
    public var mode: String?
    /// When the session last became ready. Drives the on-screen uptime timer.
    public var runningSince: Date?
    /// Connection drops in the stability window.
    public var recentDrops: Int
    /// One short line: why it is recovering or blocked.
    public var detail: String?
    /// When the app last said anything. A status that stops updating is itself a signal.
    public var updatedAt: Date

    public init(run: Run, stability: Stability, mode: String? = nil, runningSince: Date? = nil,
                recentDrops: Int = 0, detail: String? = nil, updatedAt: Date) {
        self.run = run
        self.stability = stability
        self.mode = mode
        self.runningSince = runningSince
        self.recentDrops = recentDrops
        self.detail = detail
        self.updatedAt = updatedAt
    }

    public static func off(at date: Date = Date()) -> GhostedStatus {
        GhostedStatus(run: .off, stability: .unknown, updatedAt: date)
    }

    /// The app refreshes its status about every 30 s while a session is live. Two minutes of
    /// silence means iOS suspended or killed it, and the phone may no longer be getting updates.
    public static let staleAfter: TimeInterval = 120

    public func isStale(now: Date) -> Bool {
        run != .off && now.timeIntervalSince(updatedAt) > Self.staleAfter
    }

    public var modeTitle: String? { mode.flatMap(LocationMode.init(rawValue:))?.title }
    public var modeSymbol: String { mode.flatMap(LocationMode.init(rawValue:))?.symbol ?? "location.fill" }

    /// The big word: "Running", "Reconnecting", "Stale"…
    public func headline(now: Date) -> String {
        if isStale(now: now) { return "Not updating" }
        switch run {
        case .off: return "Off"
        case .starting: return "Connecting"
        case .ready: return "Ready"
        case .running: return "Running"
        case .recovering: return "Reconnecting"
        case .blocked: return "Blocked"
        }
    }

    public var stabilityTitle: String {
        switch stability {
        case .unknown: return "—"
        case .steady: return "Steady"
        case .shaky: return "Shaky"
        case .unstable: return "Unstable"
        }
    }

    /// One line under the headline, e.g. "Drive · 1 drop in 10 min".
    public func summary(now: Date) -> String {
        if isStale(now: now) { return "Open Ghosted to check the connection" }
        if let detail, run == .blocked || run == .recovering { return detail }
        var parts: [String] = []
        if run != .off, let modeTitle { parts.append(modeTitle) }
        switch run {
        case .off: return "Using your real location"
        case .starting: parts.append("Setting up")
        case .ready: return "Connected. Not changing your location"
        case .running, .recovering, .blocked:
            if recentDrops > 0 { parts.append("\(recentDrops) drop\(recentDrops == 1 ? "" : "s") in 10 min") }
            else { parts.append(stabilityTitle) }
        }
        return parts.joined(separator: " · ")
    }
}

/// Turns connection drops into a stability word. Pure bookkeeping, so it can be tested.
public struct StabilityTracker: Equatable, Sendable {
    /// How far back a drop still counts.
    public static let window: TimeInterval = 600

    private var drops: [Date] = []

    public init() {}

    /// A drop is the connection going down and a repair starting.
    public mutating func recordDrop(at date: Date) {
        drops.append(date)
        prune(now: date)
    }

    /// A fresh session starts with a clean slate.
    public mutating func reset() { drops.removeAll() }

    public func recentDrops(now: Date) -> Int {
        drops.filter { now.timeIntervalSince($0) <= Self.window }.count
    }

    public func stability(for run: GhostedStatus.Run, now: Date) -> GhostedStatus.Stability {
        let recent = recentDrops(now: now)
        switch run {
        case .off, .starting, .ready: return .unknown
        case .blocked: return .unstable
        case .running: return recent == 0 ? .steady : recent <= 2 ? .shaky : .unstable
        case .recovering: return recent <= 1 ? .shaky : .unstable
        }
    }

    private mutating func prune(now: Date) {
        drops.removeAll { now.timeIntervalSince($0) > Self.window }
    }
}
