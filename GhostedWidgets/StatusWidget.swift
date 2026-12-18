import SwiftUI
import WidgetKit
import GhostedCore

struct StatusEntry: TimelineEntry {
    let date: Date
    let status: GhostedStatus
    /// False when the app has never published, or the two processes cannot share storage.
    let hasData: Bool
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, status: Self.sample, hasData: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let now = current()
        var entries = [now]
        // One more entry at the moment the status goes stale, so the widget flips to
        // "Not updating" on its own when the app stops reporting.
        let staleAt = now.status.updatedAt.addingTimeInterval(GhostedStatus.staleAfter + 1)
        if now.status.run != .off, staleAt > .now {
            entries.append(StatusEntry(date: staleAt, status: now.status, hasData: now.hasData))
        }
        completion(Timeline(entries: entries, policy: .after(.now.addingTimeInterval(15 * 60))))
    }

    private func current() -> StatusEntry {
        if let status = GhostedStatusStore.load() {
            return StatusEntry(date: .now, status: status, hasData: true)
        }
        return StatusEntry(date: .now, status: .off(), hasData: false)
    }

    static let sample = GhostedStatus(run: .running, stability: .steady, mode: "drive",
                                      runningSince: .now.addingTimeInterval(-754), updatedAt: .now)
}

struct GhostedStatusWidget: Widget {
    let kind = "GhostedStatus"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Ghosted status")
        .description("Whether Ghosted is running and how steady the connection is.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular,
                            .accessoryRectangular, .accessoryInline])
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    private var status: GhostedStatus { entry.status }
    private var tint: Color { status.tint(now: entry.date) }
    private var headline: String { entry.hasData ? status.headline(now: entry.date) : "No data" }
    private var summary: String {
        entry.hasData ? status.summary(now: entry.date) : "Open Ghosted once to start reporting"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Ghosted \(headline)", systemImage: status.runSymbol)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: status.runSymbol).font(.title3)
                    StabilityBars(lit: status.stabilityBars, tint: .primary)
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("Ghosted · \(headline)", systemImage: status.runSymbol).font(.headline)
                Text(summary).font(.caption).lineLimit(2)
                if status.run == .running, !status.isStale(now: entry.date), let since = status.runningSince {
                    Uptime(since: since).font(.caption2)
                }
            }
        case .systemMedium:
            HStack(spacing: 16) {
                header
                Divider()
                details
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                header
                Spacer(minLength: 0)
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: status.runSymbol)
                .font(.title2)
                .foregroundStyle(tint)
            Text(headline).font(.headline)
            HStack(spacing: 6) {
                StabilityBars(lit: entry.hasData && !status.isStale(now: entry.date) ? status.stabilityBars : 0,
                              tint: tint)
                Text(status.stabilityTitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if status.run == .running, !status.isStale(now: entry.date), let since = status.runningSince {
                row("Running for") { Uptime(since: since) }
            }
            if let title = status.modeTitle, status.run != .off { row("Mode") { Text(title) } }
            row("Drops (10 min)") { Text("\(status.recentDrops)") }
            row("Updated") { Text(status.updatedAt, style: .relative) }
            Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<V: View>(_ title: String, @ViewBuilder _ value: () -> V) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            value().font(.caption.weight(.medium)).monospacedDigit()
        }
    }
}
