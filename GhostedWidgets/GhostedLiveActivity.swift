import SwiftUI
import WidgetKit
import ActivityKit
import GhostedCore

/// Lock Screen banner and Dynamic Island for a live Ghosted session.
struct GhostedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GhostedActivityAttributes.self) { context in
            LockScreenView(status: context.state, isStale: context.isStale)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let status = context.state
            let tint = status.tint(now: .now)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.isStale ? "Not updating" : status.headline(now: .now),
                          systemImage: status.runSymbol)
                        .font(.headline)
                        .foregroundStyle(tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        Text(status.stabilityTitle).font(.caption)
                        StabilityBars(lit: context.isStale ? 0 : status.stabilityBars, tint: tint)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(status.summary(now: context.isStale ? .distantFuture : .now))
                            .font(.caption).lineLimit(2)
                        Spacer()
                        if status.run == .running, let since = status.runningSince {
                            Uptime(since: since).font(.caption.weight(.medium))
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: status.runSymbol).foregroundStyle(tint)
            } compactTrailing: {
                if status.run == .running, let since = status.runningSince {
                    Uptime(since: since).frame(maxWidth: 44).font(.caption2)
                } else {
                    StabilityBars(lit: status.stabilityBars, tint: tint)
                }
            } minimal: {
                Image(systemName: status.runSymbol).foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }
}

private struct LockScreenView: View {
    let status: GhostedStatus
    let isStale: Bool

    private var now: Date { isStale ? .distantFuture : .now }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: status.runSymbol)
                .font(.title)
                .foregroundStyle(status.tint(now: now))
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text("Ghosted · \(status.headline(now: now))").font(.headline)
                Text(status.summary(now: now)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                StabilityBars(lit: isStale ? 0 : status.stabilityBars, tint: status.tint(now: now))
                if status.run == .running, !isStale, let since = status.runningSince {
                    Uptime(since: since).font(.caption.weight(.medium))
                }
            }
        }
    }
}
