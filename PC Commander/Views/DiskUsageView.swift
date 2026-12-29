//
//  DiskUsageView.swift
//  PC Commander
//

import SwiftUI

/// Shows what is taking up space under a folder on the PC: the biggest
/// subfolders and files with size bars, drilling into folders and back up.
struct DiskUsageView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let startPath: String?

    @State private var currentPath: String?
    @State private var stack: [String] = []
    @State private var usage: UsageResponse?
    @State private var errorMessage: String?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if let usage {
                        header(usage)
                    }
                    ScrollView {
                        VStack(spacing: 10) {
                            if let errorMessage {
                                Card {
                                    Text(errorMessage)
                                        .font(.footnote)
                                        .foregroundStyle(Theme.red)
                                }
                            }

                            if isLoading && usage == nil {
                                VStack(spacing: 10) {
                                    ProgressView()
                                        .tint(Theme.cyan)
                                    Text("Measuring folder sizes…")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.dimText)
                                }
                                .padding(.top, 80)
                            } else if let usage {
                                if usage.entries.isEmpty {
                                    Text("This folder is empty")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.dimText)
                                        .padding(.top, 60)
                                } else {
                                    ForEach(usage.entries) { entry in
                                        row(entry, total: usage.total)
                                    }
                                }
                                if usage.truncated {
                                    Text("Stopped early — the sizes here are partial.")
                                        .font(.caption)
                                        .foregroundStyle(Theme.amber)
                                        .padding(.top, 4)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .refreshable { await load() }
                }
            }
            .navigationTitle(usage?.name ?? "Disk usage")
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
        .onAppear { currentPath = startPath }
    }

    private func header(_ usage: UsageResponse) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Total \(Fmt.bytes(usage.total))")
                    .font(.headline)
                if isLoading {
                    ProgressView()
                        .tint(Theme.cyan)
                        .controlSize(.small)
                }
                Spacer()
                if !stack.isEmpty {
                    Button {
                        goUp()
                    } label: {
                        Label("Up a level", systemImage: "arrow.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(usage.path)
                .font(.caption.monospaced())
                .foregroundStyle(Theme.dimText)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(_ entry: UsageEntry, total: Double) -> some View {
        if entry.isDir {
            Button {
                open(entry)
            } label: {
                rowContent(entry, total: total)
            }
            .buttonStyle(.plain)
        } else {
            rowContent(entry, total: total)
        }
    }

    private func rowContent(_ entry: UsageEntry, total: Double) -> some View {
        let fraction = total > 0 ? min(1, max(0, entry.size / total)) : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: entry.isDir ? "folder.fill" : "doc")
                    .font(.title3)
                    .foregroundStyle(entry.isDir ? Theme.cyan : Theme.dimText)
                    .frame(width: 28)
                Text(entry.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(Fmt.bytes(entry.size))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
                if entry.isDir {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(Theme.cyan)
                        .frame(width: max(2, geo.size.width * fraction))
                }
            }
            .frame(height: 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.cardStroke, lineWidth: 1)
                )
        )
    }

    private func open(_ entry: UsageEntry) {
        guard entry.isDir else { return }
        if let current = usage?.path {
            stack.append(current)
        }
        currentPath = entry.path
        usage = nil
        Task { await load() }
    }

    private func goUp() {
        guard let previous = stack.popLast() else { return }
        currentPath = previous
        usage = nil
        Task { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let result = try await app.folderUsage(path: currentPath)
            usage = result
            currentPath = result.path
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
