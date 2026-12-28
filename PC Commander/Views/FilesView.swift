//
//  FilesView.swift
//  PC Commander
//

import SwiftUI
import UIKit

/// Browser for folders inside the agent's configured file roots.
struct FilesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FolderView(path: nil)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .foregroundStyle(Theme.cyan)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

private struct FolderView: View {
    @Environment(AppState.self) private var app
    let path: String?

    @State private var listing: FileListing?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var busyFile: String?
    @State private var preview: PreviewPayload?
    @State private var sharePayload: SharePayload?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 10) {
                    if let errorMessage {
                        Card {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(Theme.red)
                        }
                    }

                    if isLoading, listing == nil {
                        ProgressView()
                            .tint(Theme.cyan)
                            .padding(.top, 60)
                    } else if let listing {
                        if listing.entries.isEmpty {
                            Text("This folder is empty")
                                .font(.footnote)
                                .foregroundStyle(Theme.dimText)
                                .padding(.top, 60)
                        } else {
                            ForEach(listing.entries) { entry in
                                row(entry)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .refreshable { await load() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: path) { await load() }
        .navigationDestination(for: String.self) { next in
            FolderView(path: next)
        }
        .sheet(item: $preview) { payload in
            ImagePreviewView(name: payload.name, image: payload.image, url: payload.url)
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: [payload.url])
        }
    }

    private var title: String {
        guard let listing else { return "Files" }
        let name = listing.path
            .split(whereSeparator: { $0 == "\\" || $0 == "/" })
            .last
            .map(String.init) ?? ""
        return name.isEmpty ? listing.path : name
    }

    private func row(_ entry: FileEntry) -> some View {
        Group {
            if entry.isDir {
                NavigationLink(value: entry.path) {
                    rowContent(entry)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await openFile(entry) }
                } label: {
                    rowContent(entry)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func rowContent(_ entry: FileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(entry))
                .font(.title3)
                .foregroundStyle(entry.isDir ? Theme.cyan : (entry.isImage ? Theme.blue : Theme.dimText))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(detailText(entry))
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
            }
            Spacer(minLength: 8)
            if busyFile == entry.path {
                ProgressView()
                    .tint(Theme.cyan)
            } else if entry.isDir {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.dimText)
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.cyan)
            }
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

    private func iconName(_ entry: FileEntry) -> String {
        if entry.isDir { return "folder.fill" }
        if entry.isImage { return "photo" }
        return "doc"
    }

    private func detailText(_ entry: FileEntry) -> String {
        let date = Date(timeIntervalSince1970: entry.modified)
        let dateText = date.formatted(date: .abbreviated, time: .shortened)
        if entry.isDir {
            return "Folder · \(dateText)"
        }
        return "\(Fmt.bytes(entry.size)) · \(dateText)"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            listing = try await app.fileListing(path: path)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func openFile(_ entry: FileEntry) async {
        busyFile = entry.path
        defer { busyFile = nil }
        do {
            let data = try await app.downloadFile(path: entry.path)
            let url = try writeTempFile(data, name: entry.name)
            if entry.isImage, let image = UIImage(data: data) {
                preview = PreviewPayload(name: entry.name, image: image, url: url)
            } else {
                sharePayload = SharePayload(url: url)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func writeTempFile(_ data: Data, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PCCommanderDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        let url = directory.appendingPathComponent(safeName.isEmpty ? "file" : safeName)
        try data.write(to: url, options: .atomic)
        return url
    }
}

private struct PreviewPayload: Identifiable {
    let id = UUID()
    let name: String
    let image: UIImage
    let url: URL
}

private struct SharePayload: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ImagePreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let image: UIImage
    let url: URL

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
                ToolbarItem(placement: .confirmationAction) {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(Theme.cyan)
                    }
                    .accessibilityLabel("Save image")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
