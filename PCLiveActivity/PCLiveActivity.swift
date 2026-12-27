import ActivityKit
import SwiftUI
import WidgetKit

/// Must match DownloadActivityAttributes in the app target exactly.
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var name: String
        var rate: Double
        var fraction: Double?
        var size: Double
        var done: Double
    }

    /// Name of the PC shown in the activity.
    var host: String
}

private enum LiveColors {
    static let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    static let background = Color(red: 0.039, green: 0.055, blue: 0.09)
    static let dim = Color.white.opacity(0.6)
}

struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenDownloadView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(LiveColors.cyan)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(Self.rateText(context.state.rate))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(LiveColors.cyan)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let fraction = context.state.fraction {
                        VStack(spacing: 4) {
                            ProgressView(value: fraction)
                                .tint(LiveColors.cyan)
                            Text("\(Int(fraction * 100))% · \(Self.bytesText(context.state.size))")
                                .font(.caption)
                                .foregroundStyle(LiveColors.dim)
                        }
                    } else {
                        Text(Self.bytesText(context.state.size))
                            .font(.caption)
                            .foregroundStyle(LiveColors.dim)
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.down")
                    .foregroundStyle(LiveColors.cyan)
            } compactTrailing: {
                Text(Self.compactRateText(context.state.rate))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(LiveColors.cyan)
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(LiveColors.cyan)
            }
            .keylineTint(LiveColors.cyan)
        }
    }

    static func rateText(_ bytesPerSecond: Double) -> String {
        bytesText(bytesPerSecond) + "/s"
    }

    /// Short form for the compact island, e.g. "12M/s".
    static func compactRateText(_ bytesPerSecond: Double) -> String {
        let rate = max(0, bytesPerSecond)
        if rate >= 1_048_576 {
            return String(format: "%.0fM/s", rate / 1_048_576)
        }
        if rate >= 1024 {
            return String(format: "%.0fK/s", rate / 1024)
        }
        return String(format: "%.0fB/s", rate)
    }

    static func bytesText(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, value)
        var index = 0
        while v >= 1024, index < units.count - 1 {
            v /= 1024
            index += 1
        }
        return index == 0
            ? String(format: "%.0f %@", v, units[index])
            : String(format: "%.1f %@", v, units[index])
    }
}

private struct LockScreenDownloadView: View {
    let context: ActivityViewContext<DownloadActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(LiveColors.cyan)
                Text(context.attributes.host.isEmpty ? "Downloading" : "Downloading · \(context.attributes.host)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LiveColors.dim)
                    .lineLimit(1)
                Spacer()
                Text(DownloadLiveActivityWidget.rateText(context.state.rate))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(LiveColors.cyan)
            }

            Text(context.state.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)

            if let fraction = context.state.fraction {
                ProgressView(value: fraction)
                    .tint(LiveColors.cyan)
                Text("\(Int(fraction * 100))% · \(DownloadLiveActivityWidget.bytesText(context.state.size))")
                    .font(.caption)
                    .foregroundStyle(LiveColors.dim)
            } else {
                Text(DownloadLiveActivityWidget.bytesText(context.state.size))
                    .font(.caption)
                    .foregroundStyle(LiveColors.dim)
            }
        }
        .padding(16)
        .activityBackgroundTint(LiveColors.background)
        .activitySystemActionForegroundColor(.white)
    }
}

@main
struct PCLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivityWidget()
    }
}
