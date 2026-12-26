//
//  DownloadsView.swift
//  PC Commander
//

import SwiftUI

struct DownloadsView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    if app.downloads.isEmpty {
                        emptyState
                    } else {
                        VStack(spacing: 12) {
                            ForEach(app.downloads) { item in
                                downloadCard(item)
                            }
                        }
                        .padding(16)
                    }
                }
                .refreshable { await app.refreshDownloads() }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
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
                 ? "Active files in your watched download folders and qBittorrent torrents show up here."
                 : "Reconnect to see live downloads.")
                .font(.footnote)
                .foregroundStyle(Theme.dimText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.top, 120)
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
                }

                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .tint(Theme.cyan)
                } else {
                    ProgressView()
                        .tint(Theme.cyan)
                }

                HStack {
                    Text(sizeText(item))
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(Fmt.rate(item.rate))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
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
