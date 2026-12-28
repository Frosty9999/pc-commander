//
//  StartupView.swift
//  PC Commander
//

import SwiftUI

/// Lists the programs Windows starts at login and lets one be disabled or re-enabled.
struct StartupView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 10) {
                        if let error = app.startupError {
                            Card {
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.red)
                            }
                        }

                        if app.startupItems.isEmpty && !isLoading {
                            emptyState
                        } else {
                            ForEach(app.startupItems) { item in
                                row(item)
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await load() }
            }
            .navigationTitle("Startup apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
            .task { await load() }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            if isLoading {
                ProgressView()
                    .tint(Theme.cyan)
            } else {
                Image(systemName: "rocket")
                    .font(.system(size: 42))
                    .foregroundStyle(Theme.dimText)
            }
            Text(app.isReachable ? (isLoading ? "Loading…" : "No startup programs") : "PC offline")
                .font(.headline)
            if !isLoading {
                Text(app.isReachable
                     ? "Windows has no startup entries under the Run keys or the Startup folders."
                     : "Connect to the PC to see its startup programs.")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .padding(.top, 90)
    }

    private func row(_ item: StartupItem) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "rocket")
                    .foregroundStyle(item.enabled ? Theme.green : Theme.dimText)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text("\(item.source == "user" ? "User" : "Machine") · \(item.location) · \(item.enabled ? "On" : "Off")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(item.enabled ? Theme.green : Theme.dimText)
                    Text(item.command)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.dimText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if app.startupBusyID == item.id {
                    ProgressView()
                        .tint(Theme.cyan)
                } else {
                    Button {
                        Task { await app.setStartupItem(item, enabled: !item.enabled) }
                    } label: {
                        Text(item.enabled ? "Disable" : "Enable")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill((item.enabled ? Theme.red : Theme.green).opacity(0.15))
                            )
                            .foregroundStyle(item.enabled ? Theme.red : Theme.green)
                    }
                    .buttonStyle(.plain)
                    .disabled(app.startupBusyID != nil)
                    .accessibilityLabel(item.enabled ? "Disable \(item.name)" : "Enable \(item.name)")
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        await app.loadStartupItems()
        isLoading = false
    }
}
