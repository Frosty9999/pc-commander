//
//  HomeView.swift
//  PC Commander
//

import SwiftUI

struct HomeView: View {
    @Environment(AppState.self) private var app
    @State private var showWakeHelp = false
    @State private var showFiles = false
    @State private var showActivity = false
    @State private var showPinEditor = false
    @State private var showLiveScreen = false
    @State private var pendingPinnedConfirmation: ControlItem?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        statusBanner

                        if !app.isReachable { offlineCard }

                        pinnedCard

                        if let snap = app.snapshot {
                            cpuCard(snap)
                            memoryCard(snap)
                            if let gpu = snap.gpu { gpuCard(gpu) }
                            if !snap.disks.isEmpty { disksCard(snap) }
                            networkCard(snap)
                            infoCard(snap)
                        }
                    }
                    .padding(16)
                }
                .refreshable { await app.refresh() }
            }
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showPinEditor = true
                    } label: {
                        Image(systemName: "pin")
                            .foregroundStyle(Theme.cyan)
                    }
                    .accessibilityLabel("Pin controls to Home")

                    Button {
                        showActivity = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(Theme.cyan)
                    }
                    .accessibilityLabel("Activity log")

                    Button {
                        showFiles = true
                    } label: {
                        Image(systemName: "folder")
                            .foregroundStyle(Theme.cyan)
                    }
                    .accessibilityLabel("Browse PC files")
                }
            }
            .sheet(isPresented: $showWakeHelp) {
                WakeHelpView()
            }
            .sheet(isPresented: $showFiles) {
                FilesView()
            }
            .sheet(isPresented: $showActivity) {
                ActivityLogView()
            }
            .sheet(isPresented: $showPinEditor) {
                PinControlsView()
            }
            .sheet(isPresented: $showLiveScreen) {
                LiveScreenView()
            }
            .confirmationDialog(
                pendingPinnedConfirmation?.confirmationTitle ?? "",
                isPresented: Binding(
                    get: { pendingPinnedConfirmation != nil },
                    set: { if !$0 { pendingPinnedConfirmation = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let item = pendingPinnedConfirmation {
                    Button(item.title, role: .destructive) {
                        pendingPinnedConfirmation = nil
                        Task { await runPinned(item) }
                    }
                    Button("Cancel", role: .cancel) { pendingPinnedConfirmation = nil }
                }
            } message: {
                Text(pendingPinnedConfirmation?.confirmationMessage ?? "")
            }
        }
    }

    // MARK: - Pinned controls

    private var pinnedItems: [ControlItem] {
        let byID = Dictionary(app.controlItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return app.pinnedControls.ids.compactMap { byID[$0] }
    }

    private var pinnedCard: some View {
        let items = pinnedItems
        return Group {
            if !items.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            SectionLabel("Pinned")
                            Spacer()
                            Button("Edit") { showPinEditor = true }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.cyan)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                            ForEach(items) { item in
                                pinnedButton(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private func pinnedButton(_ item: ControlItem) -> some View {
        Button {
            if item.isLiveScreen {
                showLiveScreen = true
            } else if item.needsConfirmation {
                pendingPinnedConfirmation = item
            } else {
                Task { await runPinned(item) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.icon)
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(item.color.opacity(0.15))
            )
            .foregroundStyle(item.color)
        }
        .buttonStyle(.plain)
        .disabled(!app.isReachable)
        .opacity(app.isReachable ? 1 : 0.45)
        .contextMenu {
            Button(role: .destructive) {
                app.pinnedControls.unpin(item.id)
            } label: {
                Label("Unpin", systemImage: "pin.slash")
            }
        }
    }

    private func runPinned(_ item: ControlItem) async {
        if item.isSpecialRecycleBin {
            await app.emptyRecycleBin()
        } else if let action = item.agentAction {
            await app.perform(action)
        }
    }

    // MARK: - Status

    private var statusBanner: some View {
        Card {
            HStack(spacing: 12) {
                Circle()
                    .fill(app.isReachable ? Theme.green : Theme.red)
                    .frame(width: 10, height: 10)
                    .shadow(color: (app.isReachable ? Theme.green : Theme.red).opacity(0.8), radius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.isReachable ? (app.snapshot?.host ?? "PC") : "Offline")
                        .font(.headline)
                    Text(app.isReachable ? "Live · updates every 1.5s" : (app.lastError ?? "Trying to reach the PC…"))
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                        .lineLimit(2)
                }
                Spacer()
                if app.isReachable, let snap = app.snapshot {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(snap.os)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Theme.blue.opacity(0.2)))
                            .foregroundStyle(Theme.blue)
                        if app.awakeActive {
                            Label("Awake", systemImage: "cup.and.saucer.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Theme.green.opacity(0.2)))
                                .foregroundStyle(Theme.green)
                                .accessibilityLabel("Keep awake is active")
                        }
                    }
                }
            }
        }
    }

    private var offlineCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(Theme.amber)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Can't reach the PC")
                            .font(.subheadline.weight(.semibold))
                        Text("Make sure the PC is awake and the agent is running. If you use a 100.x.x.x address, Tailscale must be connected on both devices.")
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                    }
                }

                HStack(spacing: 14) {
                    Button {
                        app.wakePC()
                    } label: {
                        Label("Wake PC", systemImage: "power")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.cyan)
                    .foregroundStyle(Theme.background)
                    .disabled(!app.canWake)

                    Button("How to enable Wake-on-LAN") {
                        showWakeHelp = true
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
                }

                if let message = app.wakeMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(app.canWake && message.hasPrefix("Wake packet") ? Theme.green : Theme.dimText)
                } else if !app.canWake {
                    Text("Add the PC's MAC address as mac_address in the agent's config.json, then connect once so the app picks it up.")
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                }
            }
        }
    }

    // MARK: - CPU

    private func cpuCard(_ snap: ServerSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("CPU", systemImage: "cpu")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(String(format: "%.0f%%", snap.cpu))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(color(for: snap.cpu))
                }
                Sparkline(values: app.history.map(\.cpu), color: color(for: snap.cpu))
                    .frame(height: 46)
                Text("\(snap.cores) cores")
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    // MARK: - Memory

    private func memoryCard(_ snap: ServerSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Memory", systemImage: "memorychip")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(String(format: "%.0f%%", snap.memoryPercent))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(color(for: snap.memoryPercent))
                }
                Sparkline(values: app.history.map(\.memory), color: color(for: snap.memoryPercent))
                    .frame(height: 46)
                Text("\(Fmt.bytes(snap.memoryUsed)) of \(Fmt.bytes(snap.memoryTotal)) used")
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    // MARK: - GPU

    private func gpuCard(_ gpu: GPUInfo) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("GPU", systemImage: "cpu")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(String(format: "%.0f%%", gpu.percent))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(color(for: gpu.percent))
                }
                if !gpu.name.isEmpty {
                    Text(gpu.name)
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("VRAM")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.dimText)
                        Spacer()
                        Text("\(Fmt.bytes(gpu.memoryUsed)) / \(Fmt.bytes(gpu.memoryTotal))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.dimText)
                    }
                    ProgressView(value: min(1, max(0, gpu.memoryPercent / 100)))
                        .tint(color(for: gpu.memoryPercent))
                }
            }
        }
    }

    // MARK: - Disks

    private func disksCard(_ snap: ServerSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Label("Storage", systemImage: "internaldrive")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.dimText)
                ForEach(snap.disks) { disk in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(disk.mount)
                                .font(.subheadline.monospaced())
                            Spacer()
                            Text("\(Fmt.bytes(disk.used)) / \(Fmt.bytes(disk.total))")
                                .font(.caption)
                                .foregroundStyle(Theme.dimText)
                        }
                        ProgressView(value: disk.fraction)
                            .tint(color(for: disk.fraction * 100))
                    }
                }
            }
        }
    }

    // MARK: - Network

    private func networkCard(_ snap: ServerSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label("Network", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.dimText)
                HStack(spacing: 24) {
                    statBlock(title: "Download", value: Fmt.rate(snap.network.rxRate), color: Theme.cyan, icon: "arrow.down")
                    statBlock(title: "Upload", value: Fmt.rate(snap.network.txRate), color: Theme.blue, icon: "arrow.up")
                }
            }
        }
    }

    private func statBlock(title: String, value: String, color: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(color)
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Info

    private func infoCard(_ snap: ServerSnapshot) -> some View {
        Card {
            VStack(spacing: 12) {
                infoRow("Uptime", Fmt.uptime(snap.uptime))
                if let battery = snap.battery {
                    Divider().overlay(Theme.cardStroke)
                    infoRow("Battery", "\(battery.percent)%\(battery.plugged ? " · charging" : "")")
                }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.dimText)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
    }

    private func color(for percent: Double) -> Color {
        switch percent {
        case ..<60: return Theme.cyan
        case ..<85: return Theme.amber
        default: return Theme.red
        }
    }
}
