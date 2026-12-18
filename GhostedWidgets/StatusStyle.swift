import SwiftUI
import GhostedCore

/// Colours and small pieces shared by the widget and the Live Activity.
extension GhostedStatus {
    func tint(now: Date) -> Color {
        if isStale(now: now) { return .orange }
        switch run {
        case .off: return .gray
        case .starting: return .blue
        case .ready: return .teal
        case .running: return stability == .steady ? .green : .yellow
        case .recovering: return .orange
        case .blocked: return .red
        @unknown default: return .gray
        }
    }

    var runSymbol: String {
        switch run {
        case .off: return "location.slash.fill"
        case .starting: return "antenna.radiowaves.left.and.right"
        case .ready: return "checkmark.circle.fill"
        case .running: return "location.fill"
        case .recovering: return "arrow.triangle.2.circlepath"
        case .blocked: return "exclamationmark.triangle.fill"
        @unknown default: return "questionmark.circle"
        }
    }

    var stabilityBars: Int {
        switch stability {
        case .unknown: return 0
        case .steady: return 3
        case .shaky: return 2
        case .unstable: return 1
        @unknown default: return 0
        }
    }
}

/// Three bars, like signal strength: how many are lit is how steady the connection has been.
struct StabilityBars: View {
    let lit: Int
    let tint: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < lit ? tint : Color.secondary.opacity(0.3))
                    .frame(width: 4, height: CGFloat(6 + i * 4))
            }
        }
        .accessibilityHidden(true)
    }
}

/// "Running for 12:34", ticking by itself with no timeline reloads.
struct Uptime: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer)
            .monospacedDigit()
    }
}
