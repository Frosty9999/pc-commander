//
//  DownloadsView.swift
//  PC Commander
//

import SwiftUI

struct DownloadsView: View {
    @Environment(AppState.self) private var app

    private var activeDownloads: [DownloadItem] {
        app.downloads.filter { !$0.isRecent }
    }

    private var recentDownloads: [DownloadItem] {
        app.downloads.filter(\.isRecent)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        if app.isReachable {
                            summaryCard
                        }
                        if app.downloads.isEmpty {
                            emptyState
                        } else {
                            if let message = app.torrentMessage {
                                Text(message)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.dimText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if !activeDownloads.isEmpty {
                                SectionLabel("Active")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(activeDownloads) { item in
                                    downloadCard(item)
                                }
                            }
                            if !recentDownloads.isEmpty {
                                SectionLabel("Recently downloaded")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, activeDownloads.isEmpty ? 0 : 8)
                                ForEach(recentDownloads) { item in
                                    recentCard(item)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await app.refreshDownloads() }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var summaryCard: some View {
        let speed = app.downloads.filter { !$0.isRecent }.reduce(0) { $0 + $1.rate }
        let peak = max(app.downloadSpeedHistory.max() ?? 0, 1)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Downloaded today", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(Fmt.rate(speed))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(speed > 0 ? Theme.cyan : Theme.dimText)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.bytes(app.todayDownloadBytes))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(app.todayDownloadFiles) \(app.todayDownloadFiles == 1 ? "file" : "files") finished")
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                }
                Sparkline(values: app.downloadSpeedHistory, color: Theme.cyan, maxValue: peak)
                    .frame(height: 36)
                    .accessibilityLabel("Download speed history")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 46))
                .foregroundStyle(Theme.dimText)
            Text(app.isReachable ? "Nothing downloading" : "PC offline")
                .font(.headline)
            Text(app.isReachable
                 ? "Active transfers and files downloaded in the last 24 hours show up here, from the folders in the agent's download_dirs."
                 : "Reconnect to see live downloads.")
                .font(.footnote)
                .foregroundStyle(Theme.dimText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.top, 40)
    }

    private func downloadCard(_ item: DownloadItem) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: item.isTorrent ? "arrow.down.to.line" : "doc")
                        .foregroundStyle(Theme.cyan)
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Spacer()
                    if item.isTorrent {
                        torrentButton(item)
                    }
                }

                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .tint(item.isPaused ? Theme.amber : Theme.cyan)
                } else {
                    ProgressView()
                        .tint(Theme.cyan)
                }

                HStack {
                    Text(sizeText(item))
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    if item.isPaused {
                        Text("Paused")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.amber)
                    } else {
                        Text(Fmt.rate(item.rate))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                    }
                }

                let etaText = etaText(item)
                if !etaText.isEmpty {
                    Text(etaText)
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                }
            }
        }
    }

    private func recentCard(_ item: DownloadItem) -> some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(recentDetail(item))
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func recentDetail(_ item: DownloadItem) -> String {
        let size = Fmt.bytes(item.size)
        guard let modified = item.modified else { return size }
        if Date().timeIntervalSince1970 - modified < 60 {
            return "\(size) · Just now"
        }
        let when = Date(timeIntervalSince1970: modified)
            .formatted(.relative(presentation: .named))
        return "\(size) · \(when)"
    }

    private func torrentButton(_ item: DownloadItem) -> some View {
        Group {
            if app.torrentBusyID == item.id {
                ProgressView()
                    .tint(Theme.cyan)
            } else {
                Button {
                    let action = item.isPaused ? "resume" : "pause"
                    Task { await app.controlTorrent(item, action: action) }
                } label: {
                    Label(item.isPaused ? "Resume" : "Pause",
                          systemImage: item.isPaused ? "play.fill" : "pause.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.cyan.opacity(0.15)))
                        .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
                .disabled(app.torrentBusyID != nil)
                .accessibilityLabel(item.isPaused ? "Resume \(item.name)" : "Pause \(item.name)")
            }
        }
    }

    private func sizeText(_ item: DownloadItem) -> String {
        if item.isTorrent, let fraction = item.fraction {
            return "\(Fmt.percent(fraction)) · \(Fmt.bytes(item.size))"
        }
        return Fmt.bytes(item.size)
    }

    private func etaText(_ item: DownloadItem) -> String {
        guard let eta = item.eta, eta > 0 else { return "" }
        return Fmt.eta(eta)
    }
}
