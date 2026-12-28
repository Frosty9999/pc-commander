//
//  ActivityLogView.swift
//  PC Commander
//

import SwiftUI

/// Recent actions taken from the phone, as recorded by the agent.
struct ActivityLogView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 10) {
                        if let message = app.activityError {
                            Card {
                                Text(message)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.red)
                            }
                        }

                        if app.activity.isEmpty {
                            emptyState
                        } else {
                            ForEach(app.activity) { item in
                                row(item)
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await app.refreshActivity() }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
            .task {
                while !Task.isCancelled {
                    await app.refreshActivity()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 42))
                .foregroundStyle(Theme.dimText)
            Text(app.isReachable ? "No activity yet" : "PC offline")
                .font(.headline)
            Text(app.isReachable
                 ? "Actions you take from the phone — launch buttons, media keys, mouse and keyboard input, files and timers — are recorded on the PC and listed here."
                 : "Connect to the PC to see what was done from the phone.")
                .font(.footnote)
                .foregroundStyle(Theme.dimText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.top, 90)
    }

    private func row(_ item: ActivityItem) -> some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(item.ok ? Theme.green : Theme.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.action)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let detail = item.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Text(timeText(item.time))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    private func timeText(_ epoch: Double) -> String {
        Date(timeIntervalSince1970: epoch).formatted(.dateTime.hour().minute().second())
    }
}
