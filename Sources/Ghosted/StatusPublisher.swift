// Publishes whether Ghosted is running, and how steadily, to the Home Screen widget, the Lock
// Screen and the Dynamic Island. iOS-only.

#if os(iOS)
import Foundation
import GhostedCore
#if canImport(ActivityKit)
@preconcurrency import ActivityKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Turns the session's phase and the manager's repair state into a `GhostedStatus`, then pushes it to
/// every surface: the widget (through `GhostedStatusStore`) and the Live Activity (ActivityKit).
///
/// While a session is live the status is re-sent every `heartbeat` seconds. That is what makes
/// "Not updating" mean something: if iOS freezes the app, the timestamp stops moving and the
/// widget and the Live Activity say so instead of showing a green "Running" that nobody is
/// vouching for any more.
@MainActor
final class StatusPublisher {
    /// How often a live session re-sends its status, in seconds.
    static let heartbeat: Duration = .seconds(30)

    private let session: SpoofingSession
    private let currentMode: @MainActor () -> LocationMode

    private var tracker = StabilityTracker()
    private var runningSince: Date?
    private var lastRun: GhostedStatus.Run = .off
    private var pulse: Task<Void, Never>?
    private(set) var latest = GhostedStatus.off()

    #if canImport(ActivityKit)
    private var activity: Activity<GhostedActivityAttributes>?
    #endif

    init(session: SpoofingSession, mode: @escaping @MainActor () -> LocationMode) {
        self.session = session
        self.currentMode = mode
        // Pick up a Live Activity left over from an earlier launch, so it is updated or ended
        // rather than orphaned.
        #if canImport(ActivityKit)
        activity = Activity<GhostedActivityAttributes>.activities.first
        #endif
        refresh()
    }

    /// Call whenever the phase, the manager state or the mode may have changed.
    func refresh(newDrop: Bool = false) {
        let now = Date()
        if newDrop { tracker.recordDrop(at: now) }

        let run = Self.run(phase: session.phase, manager: session.managerState,
                           simulating: session.simulatedPosition != nil)
        if run == .starting && lastRun == .off { tracker.reset() }
        if run == .running, lastRun != .running, lastRun != .recovering { runningSince = now }
        if run == .off || run == .starting || run == .ready || run == .blocked { runningSince = nil }
        lastRun = run

        var detail: String?
        switch (run, session.phase) {
        case (.blocked, .failed(let why)): detail = why
        case (.recovering, _):
            if case .recovering(let attempt) = session.managerState { detail = "Retry \(attempt)" }
        default: break
        }

        publish(GhostedStatus(
            run: run,
            stability: tracker.stability(for: run, now: now),
            mode: run == .off ? nil : currentMode().rawValue,
            runningSince: runningSince,
            recentDrops: tracker.recentDrops(now: now),
            detail: detail.map(Self.shorten),
            updatedAt: now))

        if run == .off { pulse?.cancel(); pulse = nil }
        else if pulse == nil { startPulse() }
    }

    static func run(phase: SpoofingSession.Phase, manager: LocalSpoofingManager.State,
                    simulating: Bool) -> GhostedStatus.Run {
        switch phase {
        case .idle: return .off
        case .starting: return .starting
        case .failed: return .blocked
        case .ready:
            switch manager {
            case .recovering: return .recovering
            case .failed: return .blocked
            default: return simulating ? .running : .ready
            }
        }
    }

    /// A Lock Screen line, not a paragraph.
    static func shorten(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 80 ? String(line.prefix(77)) + "…" : line
    }

    private func startPulse() {
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.heartbeat)
                if Task.isCancelled { break }
                self?.refresh()
            }
        }
    }

    // MARK: Surfaces

    private func publish(_ status: GhostedStatus) {
        let changed = status.run != latest.run || status.stability != latest.stability
            || status.mode != latest.mode || status.detail != latest.detail
        latest = status
        GhostedStatusStore.save(status)
        #if canImport(WidgetKit)
        // Reloads are budgeted by iOS, so only ask for one when something the widget shows changed.
        if changed { WidgetCenter.shared.reloadAllTimelines() }
        #endif
        pushActivity(status)
    }

    private func pushActivity(_ status: GhostedStatus) {
        #if canImport(ActivityKit)
        let content = ActivityContent(state: status,
                                      staleDate: status.updatedAt.addingTimeInterval(GhostedStatus.staleAfter))
        if status.run == .off {
            let ending = Activity<GhostedActivityAttributes>.activities
            activity = nil
            for item in ending { Task { await item.end(content, dismissalPolicy: .immediate) } }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let activity {
            Task { await activity.update(content) }
        } else {
            activity = try? Activity.request(attributes: GhostedActivityAttributes(),
                                             content: content, pushType: nil)
        }
        #endif
    }
}
#endif
