//
//  ProcessesView.swift
//  PC Commander
//

import SwiftUI

struct ProcessesView: View {
    @Environment(AppState.self) private var app
    @State private var pending: ProcessItem?
    @State private var sortByCPU = false

    private var sorted: [ProcessItem] {
        sortByCPU
            ? app.processes.sorted { $0.cpu > $1.cpu }
            : app.processes.sorted { $0.memory > $1.memory }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        Picker("Sort", selection: $sortByCPU) {
                            Text("By memory").tag(false)
                            Text("By CPU").tag(true)
                        }
                        .pickerStyle(.segmented)

                        if let message = app.processMessage {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(Theme.dimText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if sorted.isEmpty {
                            emptyState
                        } else {
                            ForEach(sorted) { item in
                                processRow(item)
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable { await app.refreshProcesses() }
            }
            .navigationTitle("Processes")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                while !Task.isCancelled {
                    await app.refreshProcesses()
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
            }
            .confirmationDialog(
                pending.map { "End \($0.name)?" } ?? "",
                isPresented: Binding(
                    get: { pending != nil },
                    set: { if !$0 { pending = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let item = pending {
                    Button("End \(item.name)", role: .destructive) {
                        pending = nil
                        Task { await app.killProcess(item) }
                    }
                    Button("Cancel", role: .cancel) { pending = nil }
                }
            } message: {
                if let item = pending {
                    Text("PID \(item.pid) will be terminated. Unsaved work in that process will be lost.")
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 42))
                .foregroundStyle(Theme.dimText)
            Text(app.isReachable ? "No processes" : "PC offline")
                .font(.headline)
            Text(app.isReachable
                 ? "Top processes by memory and CPU load from the PC."
                 : "Connect to the PC to see its processes.")
                .font(.footnote)
                .foregroundStyle(Theme.dimText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.top, 90)
    }

    private func processRow(_ item: ProcessItem) -> some View {
        Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("PID \(item.pid)")
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.dimText)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(Fmt.bytes(item.memory))
                        .font(.subheadline.monospacedDigit())
                    Text(String(format: "%.1f%% CPU", item.cpu))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.dimText)
                }
                Button {
                    pending = item
                } label: {
                    Text("End")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.red.opacity(0.16)))
                        .foregroundStyle(Theme.red)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
