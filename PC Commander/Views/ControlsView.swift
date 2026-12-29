//
//  ControlsView.swift
//  PC Commander
//

import SwiftUI
import UIKit

struct ControlsView: View {
    @Environment(AppState.self) private var app
    @State private var pendingConfirmation: PowerAction?
    @State private var showScreenshot = false
    @State private var showLiveScreen = false
    @State private var showTouchpad = false
    @State private var showEmptyBinConfirm = false
    @State private var keyText = ""
    @State private var clipboardText = ""
    @State private var copiedFromPC = false
    @State private var timerAction = "sleep"
    @State private var expandedSections: Set<String> = ControlsView.loadExpandedSections()
    @FocusState private var keyFieldFocused: Bool

    private static let expandedKey = "pc.commander.controls.expanded"

    private static func loadExpandedSections() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: expandedKey) ?? [])
    }

    private func isExpanded(_ id: String) -> Bool {
        expandedSections.contains(id)
    }

    private func toggleSection(_ id: String) {
        var set = expandedSections
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
        expandedSections = set
        UserDefaults.standard.set(Array(set).sorted(), forKey: Self.expandedKey)
    }

    private func sectionHeader(_ id: String, _ title: String, icon: String) -> some View {
        sectionHeader(id, title, icon: icon) { EmptyView() }
    }

    private func sectionHeader<Trailing: View>(
        _ id: String,
        _ title: String,
        icon: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) {
                toggleSection(id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
                    .frame(width: 22)
                SectionLabel(title)
                Spacer(minLength: 0)
                trailing()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.dimText)
                    .rotationEffect(.degrees(isExpanded(id) ? 0 : -90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded(id) ? "Expanded" : "Collapsed")
        .accessibilityHint(isExpanded(id) ? "Double tap to collapse" : "Double tap to expand")
    }

    private struct PowerAction: Identifiable {
        let id: String
        let title: String
        let message: String
        let icon: String
        let color: Color
    }

    private let mediaKeys: [(String, String, String)] = [
        ("play_pause", "play.fill", "Play / Pause"),
        ("previous", "backward.fill", "Previous"),
        ("next", "forward.fill", "Next"),
        ("volume_down", "speaker.minus.fill", "Volume −"),
        ("mute", "speaker.slash.fill", "Mute"),
        ("volume_up", "speaker.plus.fill", "Volume +"),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        if !app.isReachable {
                            offlineNote
                        }

                        mediaCard
                        volumeCard
                        brightnessCard
                        systemCard
                        timerCard
                        awakeCard
                        inputCard
                        clipboardCard
                        displayCard
                        if let info = app.serverInfo,
                           !info.apps.isEmpty || !info.commands.isEmpty {
                            shortcutsCard(info)
                        }

                        if let msg = app.lastActionMessage {
                            Text(msg)
                                .font(.footnote)
                                .foregroundStyle(Theme.green)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Controls")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: app.isReachable) {
                if app.isReachable {
                    await app.loadVolume()
                    await app.loadAudioOutputs()
                    await app.loadBrightness()
                    await app.loadClipboardHistory()
                }
            }
            .onAppear {
                if app.isReachable {
                    Task {
                        await app.loadVolume()
                        await app.loadAudioOutputs()
                        await app.loadBrightness()
                        await app.loadClipboardHistory()
                    }
                }
            }
            .confirmationDialog(
                pendingConfirmation?.title ?? "",
                isPresented: Binding(
                    get: { pendingConfirmation != nil },
                    set: { if !$0 { pendingConfirmation = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = pendingConfirmation {
                    Button(action.title, role: .destructive) {
                        let id = action.id
                        pendingConfirmation = nil
                        Task { await app.perform(id) }
                    }
                    Button("Cancel", role: .cancel) { pendingConfirmation = nil }
                }
            } message: {
                Text(pendingConfirmation?.message ?? "")
            }
            .alert("Empty the Recycle Bin?", isPresented: $showEmptyBinConfirm) {
                Button("Empty", role: .destructive) {
                    Task { await app.emptyRecycleBin() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Everything in the PC's Recycle Bin will be permanently deleted. This cannot be undone.")
            }
            .sheet(isPresented: $showScreenshot) {
                ScreenshotView()
            }
            .sheet(isPresented: $showLiveScreen) {
                LiveScreenView()
            }
            .sheet(isPresented: $showTouchpad) {
                TouchpadSheet()
            }
        }
    }

    private var offlineNote: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(Theme.amber)
                Text("PC offline — actions will fail until it reconnects.")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    // MARK: - Media

    private var mediaCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader("media", "Media & volume", icon: "play.circle.fill")
                if isExpanded("media") {
                    if let playing = app.snapshot?.nowPlaying {
                        nowPlayingView(playing)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(mediaKeys, id: \.0) { key in
                            Button {
                                Task { await app.perform(key.0) }
                            } label: {
                                VStack(spacing: 8) {
                                    Image(systemName: key.1)
                                        .font(.title3)
                                    Text(key.2)
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.white.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                        }
                    }
                }
            }
        }
    }

    private func nowPlayingView(_ playing: NowPlaying) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.cyan)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(playing.title.isEmpty ? playing.artist : playing.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !playing.title.isEmpty && !playing.artist.isEmpty {
                    Text(playing.artist)
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.cyan.opacity(0.10))
        )
    }

    // MARK: - System

    private var volumeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("volume", "Volume", icon: "speaker.wave.2.fill") {
                    Text("\(app.volume)%")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.cyan)
                }
                if isExpanded("volume") {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                        Slider(
                            value: Binding(
                                get: { Double(app.volume) },
                                set: { app.previewVolume(Int($0.rounded())) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        .tint(Theme.cyan)
                        .disabled(!app.isReachable)
                        .accessibilityLabel("PC volume")
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                    }
                    if let active = app.audioOutputs.first(where: \.active) {
                        if app.audioOutputs.count > 1 {
                            HStack(spacing: 8) {
                                Image(systemName: "headphones")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dimText)
                                Menu {
                                    ForEach(app.audioOutputs) { device in
                                        Button {
                                            Task { await app.setAudioOutput(device) }
                                        } label: {
                                            if device.active {
                                                Label(device.name, systemImage: "checkmark")
                                            } else {
                                                Text(device.name)
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(active.name)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(Theme.cyan)
                                }
                                .disabled(app.isSwitchingOutput || !app.isReachable)
                                .accessibilityLabel("Output device: \(active.name)")
                                if app.isSwitchingOutput {
                                    ProgressView()
                                        .tint(Theme.cyan)
                                }
                                Spacer(minLength: 0)
                            }
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "headphones")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dimText)
                                Text("No other output devices")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dimText)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    if let error = app.audioOutputError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                    if let error = app.volumeError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    private var brightnessCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("brightness", "Brightness", icon: "sun.max.fill") {
                    if app.brightnessAvailable == true {
                        Text("\(app.brightness)%")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Theme.amber)
                    }
                }
                if isExpanded("brightness") {
                    if app.brightnessAvailable == false {
                        HStack(spacing: 8) {
                            Image(systemName: "sun.min")
                                .foregroundStyle(Theme.dimText)
                            Text("This PC has no adjustable display (for example a desktop monitor).")
                                .font(.caption)
                                .foregroundStyle(Theme.dimText)
                        }
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "sun.min.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.dimText)
                            Slider(
                                value: Binding(
                                    get: { Double(app.brightness) },
                                    set: { app.previewBrightness(Int($0.rounded())) }
                                ),
                                in: 0...100,
                                step: 1
                            )
                            .tint(Theme.amber)
                            .disabled(!app.isReachable)
                            .accessibilityLabel("Display brightness")
                            Image(systemName: "sun.max.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.dimText)
                        }
                    }
                    if let error = app.brightnessError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    private var systemCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader("system", "System", icon: "power")
                if isExpanded("system") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                        actionButton("Lock", icon: "lock.fill", color: Theme.blue) {
                            Task { await app.perform("lock") }
                        }
                        actionButton("Sleep", icon: "moon.zzz.fill", color: Theme.blue) {
                            Task { await app.perform("sleep") }
                        }
                        actionButton("Restart", icon: "arrow.clockwise", color: Theme.amber) {
                            pendingConfirmation = PowerAction(
                                id: "restart", title: "Restart the PC?",
                                message: "Restarting closes everything that is open.",
                                icon: "arrow.clockwise", color: Theme.amber)
                        }
                        actionButton("Shut down", icon: "power", color: Theme.red) {
                            pendingConfirmation = PowerAction(
                                id: "shutdown", title: "Shut down the PC?",
                                message: "All running programs will be closed.",
                                icon: "power", color: Theme.red)
                        }
                    }

                    Button {
                        showEmptyBinConfirm = true
                    } label: {
                        HStack(spacing: 8) {
                            if app.isEmptyingRecycleBin {
                                ProgressView().tint(Theme.amber)
                            } else {
                                Image(systemName: "trash")
                            }
                            Text(app.isEmptyingRecycleBin ? "Emptying…" : "Empty Recycle Bin")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.amber.opacity(0.15))
                        )
                        .foregroundStyle(Theme.amber)
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isEmptyingRecycleBin || !app.isReachable)

                    if let message = app.recycleMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.green)
                    }
                    if let error = app.recycleError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    private func actionButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(color.opacity(0.15))
            )
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sleep timer

    private let timerDelays: [(minutes: Int, label: String)] = [
        (15, "15 min"),
        (30, "30 min"),
        (60, "1 hour"),
        (120, "2 hours"),
    ]

    private var timerCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader("timer", "Sleep timer", icon: "timer") {
                    if let status = app.timerStatus, status.active {
                        Text("Active")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.amber)
                    }
                }
                if isExpanded("timer") {
                    if let status = app.timerStatus, status.active {
                        activeTimerView(status)
                    } else {
                        Picker("Action", selection: $timerAction) {
                            Text("Sleep").tag("sleep")
                            Text("Shut down").tag("shutdown")
                        }
                        .pickerStyle(.segmented)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                            ForEach(timerDelays, id: \.minutes) { delay in
                                Button {
                                    Task {
                                        await app.setSleepTimer(action: timerAction, minutes: delay.minutes)
                                    }
                                } label: {
                                    Text(delay.label)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(Theme.amber.opacity(0.15))
                                        )
                                        .foregroundStyle(Theme.amber)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let message = app.timerMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                    }
                }
            }
        }
    }

    private func activeTimerView(_ status: TimerStatus) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "hourglass")
                .font(.title2)
                .foregroundStyle(Theme.amber)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, status.remaining - context.date.timeIntervalSince(app.timerFetchedAt))
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.action == "shutdown" ? "Shut down in" : "Sleep in")
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                    Text(formatCountdown(remaining))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }

            Spacer()

            Button {
                Task { await app.cancelSleepTimer() }
            } label: {
                Text("Cancel")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.red)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Theme.red.opacity(0.16)))
            }
            .buttonStyle(.plain)
        }
    }

    private func formatCountdown(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    // MARK: - Clipboard

    private var canSendClipboard: Bool {
        !clipboardText.isEmpty && app.isReachable
    }

    private var clipboardCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("clipboard", "Clipboard", icon: "doc.on.clipboard")
                if isExpanded("clipboard") {
                    HStack(spacing: 8) {
                        TextField("Text to send to the PC", text: $clipboardText, axis: .vertical)
                            .lineLimit(1...4)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.black.opacity(0.3))
                            )
                        Button {
                            let text = clipboardText
                            Task {
                                if await app.sendClipboard(text) {
                                    clipboardText = ""
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(canSendClipboard ? Theme.cyan : Theme.dimText)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSendClipboard)
                        .accessibilityLabel("Send to the PC clipboard")
                    }

                    Button {
                        copiedFromPC = false
                        Task { await app.fetchClipboard() }
                    } label: {
                        HStack(spacing: 8) {
                            if app.isLoadingClipboard {
                                ProgressView().tint(Theme.blue)
                            } else {
                                Image(systemName: "doc.on.clipboard")
                            }
                            Text("Fetch PC clipboard")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.blue.opacity(0.15))
                        )
                        .foregroundStyle(Theme.blue)
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isLoadingClipboard || !app.isReachable)

                    if let text = app.clipboardFromPC {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("On the PC's clipboard")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dimText)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = text
                                    copiedFromPC = true
                                } label: {
                                    Label(copiedFromPC ? "Copied" : "Copy",
                                          systemImage: copiedFromPC ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Theme.cyan)
                                }
                                .buttonStyle(.plain)
                                .disabled(text.isEmpty)
                            }
                            Text(text.isEmpty ? "Empty" : text)
                                .font(.subheadline)
                                .foregroundStyle(text.isEmpty ? Theme.dimText : .white)
                                .textSelection(.enabled)
                                .lineLimit(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.black.opacity(0.25))
                        )
                    }

                    if let message = app.clipboardMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.green)
                    }
                    if let error = app.clipboardError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }

                    if !app.clipboardHistory.isEmpty {
                        Divider().overlay(Theme.cardStroke)
                        Text("Recent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.dimText)
                        ForEach(app.clipboardHistory) { item in
                            clipboardHistoryRow(item)
                        }
                    }
                    if let historyError = app.clipboardHistoryError {
                        Text(historyError)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    private func clipboardHistoryRow(_ item: ClipboardHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.text)
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(2)
            HStack(spacing: 10) {
                Text(item.source == "sent" ? "Sent" : "Fetched")
                    .font(.caption2)
                    .foregroundStyle(Theme.dimText)
                Text(Date(timeIntervalSince1970: item.time).formatted(.dateTime.hour().minute()))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
                Spacer()
                Button {
                    UIPasteboard.general.string = item.text
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy to the phone clipboard")
                Button {
                    Task { await app.sendClipboard(item.text) }
                } label: {
                    Label("To PC", systemImage: "arrow.up.circle")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.green)
                }
                .buttonStyle(.plain)
                .disabled(!app.isReachable)
                .accessibilityLabel("Put on the PC clipboard")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.25))
        )
    }

    // MARK: - Keep awake

    private var awakeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("awake", "Keep awake", icon: "cup.and.saucer.fill") {
                    if app.awakeActive {
                        Text("Active")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.green)
                    }
                }
                if isExpanded("awake") {
                    Toggle(isOn: Binding(
                        get: { app.awakeActive },
                        set: { on in Task { await app.setKeepAwake(on) } }
                    )) {
                        HStack(spacing: 10) {
                            Image(systemName: "cup.and.saucer.fill")
                                .foregroundStyle(app.awakeActive ? Theme.green : Theme.dimText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Stop the PC from sleeping")
                                    .font(.subheadline.weight(.semibold))
                                Text(app.awakeActive
                                     ? "Active — stays on until you switch this off"
                                     : "The PC can sleep as usual")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dimText)
                            }
                        }
                    }
                    .tint(Theme.green)
                    .disabled(!app.isReachable)

                    if let error = app.awakeError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    // MARK: - Input

    private var inputCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("input", "Input", icon: "keyboard")
                if isExpanded("input") {
                    Button {
                        showTouchpad = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "computermouse")
                            Text("Touchpad")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .opacity(0.6)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.cyan.opacity(0.15))
                        )
                        .foregroundStyle(Theme.cyan)
                    }
                    .buttonStyle(.plain)

                    Divider().overlay(Theme.cardStroke)

                    SectionLabel("Keyboard")

                    HStack(spacing: 8) {
                        TextField("Type on the PC…", text: $keyText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($keyFieldFocused)
                            .submitLabel(.send)
                            .onSubmit { sendTypedText() }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                        Button {
                            sendTypedText()
                        } label: {
                            Image(systemName: "paperplane.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(Theme.cyan.opacity(0.18)))
                                .foregroundStyle(Theme.cyan)
                        }
                        .buttonStyle(.plain)
                        .disabled(keyText.isEmpty)
                        .accessibilityLabel("Send text")
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        keyButton("Esc") { sendKey("esc") }
                        keyButton("Tab") { sendKey("tab") }
                        keyButton("⌫") { sendKey("backspace") }
                        keyButton("Enter") { sendKey("enter") }
                        keyButton("←") { sendKey("left") }
                        keyButton("↑") { sendKey("up") }
                        keyButton("↓") { sendKey("down") }
                        keyButton("→") { sendKey("right") }
                    }

                    HStack(spacing: 8) {
                        keyButton("Ctrl+C") { sendKey("c", ["ctrl"]) }
                        keyButton("Ctrl+V") { sendKey("v", ["ctrl"]) }
                        keyButton("Ctrl+A") { sendKey("a", ["ctrl"]) }
                    }

                    if let error = app.keyboardError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func sendTypedText() {
        let text = keyText
        guard !text.isEmpty else { return }
        Task {
            if await app.typeText(text) {
                keyText = ""
            }
        }
    }

    private func sendKey(_ key: String, _ modifiers: [String] = []) {
        Task { await app.pressKey(key, modifiers: modifiers) }
    }

    // MARK: - Display

    private var displayCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("display", "Display", icon: "display")
                if isExpanded("display") {
                    if app.displays.count > 1 {
                        Picker("Display to capture", selection: Binding(
                            get: { app.selectedDisplay },
                            set: { app.selectedDisplay = $0 }
                        )) {
                            ForEach(app.displays) { display in
                                Text(display.name).tag(display.index)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Theme.cyan)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        Task {
                            await app.captureScreenshot()
                            if app.screenshot != nil {
                                showScreenshot = true
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if app.isLoadingScreenshot {
                                ProgressView().tint(Theme.cyan)
                            } else {
                                Image(systemName: "camera.viewfinder")
                            }
                            Text(app.isLoadingScreenshot ? "Capturing…" : "Capture screenshot")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.cyan.opacity(0.15))
                        )
                        .foregroundStyle(Theme.cyan)
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isLoadingScreenshot || !app.isReachable)

                    Button {
                        showLiveScreen = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.rectangle")
                            Text("Live screen")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Theme.blue.opacity(0.15))
                        )
                        .foregroundStyle(Theme.blue)
                    }
                    .buttonStyle(.plain)
                    .disabled(!app.isReachable)

                    if let error = app.screenshotError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }

    // MARK: - Whitelisted apps & commands

    private func shortcutsCard(_ info: ServerInfo) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader("shortcuts", "Apps & commands", icon: "square.grid.2x2.fill")
                if isExpanded("shortcuts") {
                    if !info.apps.isEmpty {
                        SectionLabel("Launch apps")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                            ForEach(info.apps, id: \.self) { name in
                                actionButton(name, icon: "app.badge", color: Theme.cyan) {
                                    Task { await app.perform("launch:\(name)") }
                                }
                            }
                        }
                    }
                    if !info.commands.isEmpty {
                        SectionLabel("Commands")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                            ForEach(info.commands, id: \.self) { name in
                                actionButton(name, icon: "terminal.fill", color: Theme.green) {
                                    Task { await app.perform("command:\(name)") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
