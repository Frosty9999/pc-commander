//
//  ControlsView.swift
//  PC Commander
//

import SwiftUI

struct ControlsView: View {
    @Environment(AppState.self) private var app
    @State private var pendingConfirmation: PowerAction?
    @State private var showScreenshot = false
    @State private var showTouchpad = false
    @State private var keyText = ""
    @State private var timerAction = "sleep"
    @FocusState private var keyFieldFocused: Bool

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
                        systemCard
                        timerCard
                        inputCard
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
            .sheet(isPresented: $showScreenshot) {
                ScreenshotView()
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
                SectionLabel("Media & volume")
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

    // MARK: - System

    private var systemCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel("System")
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
                SectionLabel("Sleep timer")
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

    // MARK: - Input

    private var inputCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Input")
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
                SectionLabel("Display")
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

                if let error = app.screenshotError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Theme.red)
                }
            }
        }
    }

    // MARK: - Whitelisted apps & commands

    private func shortcutsCard(_ info: ServerInfo) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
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
