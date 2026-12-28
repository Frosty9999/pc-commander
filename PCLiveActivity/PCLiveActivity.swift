import ActivityKit
import AppIntents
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
    static let green = Color(red: 0.20, green: 0.85, blue: 0.55)
    static let amber = Color(red: 0.98, green: 0.66, blue: 0.20)
    static let red = Color(red: 0.95, green: 0.36, blue: 0.36)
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

// MARK: - Home screen widget

/// The pieces of /api/status the widget needs. Matches the app's ServerSnapshot JSON.
struct PCWidgetSnapshot: Codable, Hashable {
    var host: String
    var os: String
    var uptime: Double
    var cpu: Double
    var memoryPercent: Double
    var memoryUsed: Double
    var memoryTotal: Double

    enum CodingKeys: String, CodingKey {
        case host, os, uptime, cpu
        case memoryPercent = "memory_percent"
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
    }
}

struct PCWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: PCWidgetSnapshot?
    let online: Bool
    let host: String
    let updated: Date?
}

struct PCWidgetProvider: TimelineProvider {
    private let defaults = UserDefaults(suiteName: "group.com.organizationName.PC-Commander.shared")

    func placeholder(in context: Context) -> PCWidgetEntry {
        PCWidgetEntry(
            date: Date(),
            snapshot: PCWidgetSnapshot(
                host: "DESKTOP-PC",
                os: "Windows",
                uptime: 7200,
                cpu: 24,
                memoryPercent: 42,
                memoryUsed: 6_700_000_000,
                memoryTotal: 16_000_000_000
            ),
            online: true,
            host: "DESKTOP-PC",
            updated: Date()
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (PCWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            completion(cachedEntry())
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PCWidgetEntry>) -> Void) {
        Task {
            let entry = await fetchEntry()
            let next = Date().addingTimeInterval(15 * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    private func cachedSnapshot() -> PCWidgetSnapshot? {
        guard let data = defaults?.data(forKey: "pc.widget.snapshot") else { return nil }
        return try? JSONDecoder().decode(PCWidgetSnapshot.self, from: data)
    }

    private func cachedEntry() -> PCWidgetEntry {
        let snapshot = cachedSnapshot()
        let updated = defaults?.object(forKey: "pc.widget.updated") as? Date
        let online = defaults?.bool(forKey: "pc.widget.online") ?? false
        return PCWidgetEntry(
            date: Date(),
            snapshot: snapshot,
            online: online,
            host: snapshot?.host ?? "",
            updated: updated
        )
    }

    private func fetchEntry() async -> PCWidgetEntry {
        guard let base = defaults?.string(forKey: "pc.widget.baseURL"), !base.isEmpty,
              let url = URL(string: base),
              let token = defaults?.string(forKey: "pc.widget.token"), !token.isEmpty else {
            return cachedEntry()
        }

        var request = URLRequest(url: url.appendingPathComponent("api/status"))
        request.timeoutInterval = 8
        request.setValue(token, forHTTPHeaderField: "X-PC-Token")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let snapshot = try JSONDecoder().decode(PCWidgetSnapshot.self, from: data)
            let now = Date()
            if let encoded = try? JSONEncoder().encode(snapshot) {
                defaults?.set(encoded, forKey: "pc.widget.snapshot")
            }
            defaults?.set(true, forKey: "pc.widget.online")
            defaults?.set(now, forKey: "pc.widget.updated")
            return PCWidgetEntry(date: now, snapshot: snapshot, online: true, host: snapshot.host, updated: now)
        } catch {
            let now = Date()
            defaults?.set(false, forKey: "pc.widget.online")
            defaults?.set(now, forKey: "pc.widget.updated")
            let snapshot = cachedSnapshot()
            return PCWidgetEntry(date: now, snapshot: snapshot, online: false, host: snapshot?.host ?? "", updated: now)
        }
    }
}

struct PCStatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PCCommanderStatsWidget", provider: PCWidgetProvider()) { entry in
            PCStatsWidgetView(entry: entry)
        }
        .configurationDisplayName("PC Stats")
        .description("CPU, memory and connection status for your paired PC.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PCStatsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PCWidgetEntry

    var body: some View {
        Group {
            if family == .systemSmall {
                smallView
            } else {
                mediumView
            }
        }
        .containerBackground(for: .widget) {
            LiveColors.background
        }
    }

    // MARK: - Small

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if entry.online, let snap = entry.snapshot {
                Spacer(minLength: 2)
                Text("CPU")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LiveColors.dim)
                Text("\(Int(snap.cpu.rounded()))%")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(loadColor(snap.cpu))
                Spacer(minLength: 2)
                memoryBar(snap)
            } else {
                Spacer()
                Text("Offline")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Text("Open the app to reconnect")
                    .font(.caption2)
                    .foregroundStyle(LiveColors.dim)
                Spacer()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(entry.online ? LiveColors.green : LiveColors.red)
                .frame(width: 8, height: 8)
            Text(entry.host.isEmpty ? "PC" : entry.host)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
            Spacer(minLength: 0)
            if entry.online {
                Text("Online")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LiveColors.green)
            }
        }
    }

    private func memoryBar(_ snap: PCWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Memory")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LiveColors.dim)
                Spacer()
                Text("\(Int(snap.memoryPercent.rounded()))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(LiveColors.cyan)
            }
            ProgressView(value: min(1, max(0, snap.memoryPercent / 100)))
                .tint(LiveColors.cyan)
        }
    }

    // MARK: - Medium

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.online ? LiveColors.green : LiveColors.red)
                    .frame(width: 8, height: 8)
                Text(entry.host.isEmpty ? "PC Commander" : entry.host)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(entry.online ? "Online" : "Offline")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(entry.online ? LiveColors.green : LiveColors.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill((entry.online ? LiveColors.green : LiveColors.red).opacity(0.15))
                    )
            }

            if entry.online, let snap = entry.snapshot {
                HStack(spacing: 18) {
                    metric(
                        title: "CPU",
                        value: "\(Int(snap.cpu.rounded()))%",
                        fraction: snap.cpu / 100,
                        detail: nil,
                        color: loadColor(snap.cpu)
                    )
                    metric(
                        title: "Memory",
                        value: "\(Int(snap.memoryPercent.rounded()))%",
                        fraction: snap.memoryPercent / 100,
                        detail: "\(DownloadLiveActivityWidget.bytesText(snap.memoryUsed)) / \(DownloadLiveActivityWidget.bytesText(snap.memoryTotal))",
                        color: LiveColors.cyan
                    )
                }
                Spacer(minLength: 0)
                if let updated = entry.updated {
                    HStack(spacing: 4) {
                        Text("Updated")
                        Text(updated, format: .dateTime.hour().minute())
                    }
                    .font(.caption2)
                    .foregroundStyle(LiveColors.dim)
                }
            } else {
                Spacer()
                Text("PC offline")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Open PC Commander to reconnect")
                    .font(.caption)
                    .foregroundStyle(LiveColors.dim)
                Spacer()
            }
        }
    }

    private func metric(title: String, value: String, fraction: Double, detail: String?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(LiveColors.dim)
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(color)
            ProgressView(value: min(1, max(0, fraction)))
                .tint(color)
            if let detail {
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(LiveColors.dim)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadColor(_ percent: Double) -> Color {
        switch percent {
        case ..<60: return LiveColors.cyan
        case ..<85: return LiveColors.amber
        default: return LiveColors.red
        }
    }
}

// MARK: - Control Center controls

enum PCControlDefaults {
    static let suite = "group.com.organizationName.PC-Commander.shared"
    static let baseURLKey = "pc.widget.baseURL"
    static let tokenKey = "pc.widget.token"
    static let awakeKey = "pc.widget.awake"
    static let lockKind = "PCCommanderLockControl"
    static let keepAwakeKind = "PCCommanderKeepAwakeControl"
}

enum PCControlError: Error, CustomLocalizedStringResourceConvertible {
    case notPaired
    case unreachable
    case server(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notPaired:
            return "Open PC Commander and pair your PC first."
        case .unreachable:
            return "Can't reach the PC. Check that it is on and the agent is running."
        case .server(let message):
            return LocalizedStringResource(stringLiteral: message)
        }
    }
}

enum PCControlClient {
    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: PCControlDefaults.suite)
    }

    static var cachedAwake: Bool {
        defaults?.bool(forKey: PCControlDefaults.awakeKey) ?? false
    }

    static func storeAwake(_ on: Bool) {
        defaults?.set(on, forKey: PCControlDefaults.awakeKey)
    }

    static func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        guard let base = defaults?.string(forKey: PCControlDefaults.baseURLKey), !base.isEmpty,
              let url = URL(string: base),
              let token = defaults?.string(forKey: PCControlDefaults.tokenKey), !token.isEmpty else {
            throw PCControlError.notPaired
        }
        var request = URLRequest(url: url.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 8
        request.setValue(token, forHTTPHeaderField: "X-PC-Token")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw PCControlError.unreachable
        }
        guard let http = response as? HTTPURLResponse else {
            throw PCControlError.unreachable
        }
        if http.statusCode == 401 {
            throw PCControlError.server("The PC rejected the pairing token.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let message = object["error"] as? String {
                throw PCControlError.server(message)
            }
            throw PCControlError.server("The PC returned status \(http.statusCode).")
        }
        return data
    }

    static func lockPC() async throws {
        _ = try await request("/api/action", method: "POST", body: ["action": "lock"])
    }

    static func isKeepAwakeOn() async throws -> Bool {
        struct AwakeStatus: Codable {
            var active: Bool
        }
        let data = try await request("/api/awake")
        let status = try JSONDecoder().decode(AwakeStatus.self, from: data)
        storeAwake(status.active)
        return status.active
    }

    static func setKeepAwake(_ on: Bool) async throws {
        _ = try await request("/api/awake", method: "POST", body: ["on": on])
        storeAwake(on)
    }
}

struct LockPCControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock PC"
    static let description = IntentDescription("Locks the screen of the paired PC.")

    func perform() async throws -> some IntentResult {
        try await PCControlClient.lockPC()
        return .result()
    }
}

struct SetKeepAwakeControlIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Keep PC Awake"

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await PCControlClient.setKeepAwake(value)
        return .result()
    }
}

struct KeepAwakeControlValueProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        do {
            return try await PCControlClient.isKeepAwakeOn()
        } catch {
            return PCControlClient.cachedAwake
        }
    }
}

struct LockPCControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: PCControlDefaults.lockKind) {
            ControlWidgetButton(action: LockPCControlIntent()) {
                Label("Lock PC", systemImage: "lock.fill")
            }
        }
        .displayName("Lock PC")
        .description("Locks the screen of your paired PC.")
    }
}

struct KeepAwakeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: PCControlDefaults.keepAwakeKind,
            provider: KeepAwakeControlValueProvider()
        ) { isOn in
            ControlWidgetToggle(
                "Keep Awake",
                isOn: isOn,
                action: SetKeepAwakeControlIntent()
            ) { on in
                Label(on ? "On" : "Off", systemImage: on ? "cup.and.saucer.fill" : "cup.and.saucer")
            }
            .tint(LiveColors.green)
        }
        .displayName("Keep PC Awake")
        .description("Stops your paired PC from sleeping.")
    }
}

@main
struct PCLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivityWidget()
        PCStatsWidget()
        LockPCControl()
        KeepAwakeControl()
    }
}
