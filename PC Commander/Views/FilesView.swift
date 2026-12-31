//
//  FilesView.swift
//  PC Commander
//

import SwiftUI
import AVFoundation
import PDFKit
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

private enum FileSearchMode: String, CaseIterable, Identifiable {
    case name
    case content

    var id: String { rawValue }
    var label: String { self == .name ? "Names" : "Contents" }
}

private enum FileSortKey: String, CaseIterable, Identifiable {
    case name
    case modified
    case size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Name"
        case .modified: return "Date modified"
        case .size: return "Size"
        }
    }
}

/// The fields a file listing row can be sorted by.
private protocol SortableFileItem {
    var name: String { get }
    var isDir: Bool { get }
    var size: Double { get }
    var modified: Double { get }
}

extension FileEntry: SortableFileItem {}
extension SearchResult: SortableFileItem {}

/// Orders folders first, then by the chosen field, ascending or descending.
private func sortedFiles<T: SortableFileItem>(_ items: [T], key: FileSortKey, ascending: Bool) -> [T] {
    items.sorted { lhs, rhs in
        if lhs.isDir != rhs.isDir { return lhs.isDir }
        let primary: ComparisonResult
        switch key {
        case .name:
            primary = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        case .modified:
            primary = compareNumbers(lhs.modified, rhs.modified)
        case .size:
            primary = compareNumbers(lhs.size, rhs.size)
        }
        if primary == .orderedSame {
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return ascending ? primary == .orderedAscending : primary == .orderedDescending
    }
}

private func compareNumbers(_ lhs: Double, _ rhs: Double) -> ComparisonResult {
    if lhs == rhs { return .orderedSame }
    return lhs < rhs ? .orderedAscending : .orderedDescending
}

/// Browser for folders inside the agent's configured file roots.
struct FilesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var searchMode: FileSearchMode = .name
    @AppStorage("pc.commander.fileSortKey") private var sortKey: FileSortKey = .name
    @AppStorage("pc.commander.fileSortAscending") private var sortAscending = true

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if trimmedSearch.isEmpty {
                    FolderView(path: nil)
                } else {
                    VStack(spacing: 0) {
                        Picker("Search in", selection: $searchMode) {
                            ForEach(FileSearchMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                        SearchResultsView(query: trimmedSearch, mode: searchMode)
                    }
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search the PC"
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    sortMenu
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var sortMenu: some View {
        Menu {
            Section("Sort by") {
                ForEach(FileSortKey.allCases) { key in
                    Button {
                        sortKey = key
                    } label: {
                        if sortKey == key {
                            Label(key.title, systemImage: "checkmark")
                        } else {
                            Text(key.title)
                        }
                    }
                }
            }
            Section("Order") {
                Button {
                    sortAscending = true
                } label: {
                    if sortAscending {
                        Label("Ascending", systemImage: "checkmark")
                    } else {
                        Text("Ascending")
                    }
                }
                Button {
                    sortAscending = false
                } label: {
                    if !sortAscending {
                        Label("Descending", systemImage: "checkmark")
                    } else {
                        Text("Descending")
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .foregroundStyle(Theme.cyan)
        }
        .accessibilityLabel("Sort files")
        .accessibilityValue("\(sortKey.title), \(sortAscending ? "ascending" : "descending")")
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
    @State private var textPreview: TextPreviewPayload?
    @State private var pdfPreview: PDFPreviewPayload?
    @State private var mediaPreview: MediaPreviewPayload?
    @State private var sharePayload: SharePayload?
    @State private var showUploadOptions = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var uploadItem: PhotosPickerItem?
    @State private var isUploading = false
    @State private var statusMessage: String?
    @State private var renameTarget: FileEntry?
    @State private var renameText = ""
    @State private var deleteTarget: FileEntry?
    @State private var moveTarget: FileEntry?
    @State private var showNewFolderPrompt = false
    @State private var newFolderName = ""
    @State private var showDiskUsage = false
    @State private var showScanner = false
    @State private var pendingScan: Data?
    @State private var scanName = ""
    @State private var showScanNamePrompt = false
    @AppStorage("pc.commander.fileSortKey") private var sortKey: FileSortKey = .name
    @AppStorage("pc.commander.fileSortAscending") private var sortAscending = true

    private var sortedEntries: [FileEntry] {
        guard let listing else { return [] }
        return sortedFiles(listing.entries, key: sortKey, ascending: sortAscending)
    }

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

                    if let statusMessage {
                        Card {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.green)
                                Text(statusMessage)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.green)
                            }
                        }
                    }

                    uploadButton
                    diskUsageButton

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
                            ForEach(sortedEntries) { entry in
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
        .sheet(item: $textPreview) { payload in
            TextPreviewView(payload: payload)
        }
        .sheet(item: $pdfPreview) { payload in
            PDFPreviewView(name: payload.name, document: payload.document)
        }
        .sheet(item: $mediaPreview) { payload in
            MediaPlayerView(payload: payload)
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: [payload.url])
        }
        .confirmationDialog("Upload to this folder", isPresented: $showUploadOptions, titleVisibility: .visible) {
            Button("Photo library") { showPhotoPicker = true }
            Button("Choose file") { showFileImporter = true }
            Button("Scan document") { startScanner() }
            Button("New folder") {
                newFolderName = ""
                showNewFolderPrompt = true
            }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $uploadItem, matching: .images)
        .onChange(of: uploadItem) { _, item in
            guard let item else { return }
            Task { await uploadPhoto(item) }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await uploadPickedFile(url) }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .alert(
            "Rename",
            isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )
        ) {
            TextField("New name", text: $renameText)
                .autocorrectionDisabled()
            Button("Rename") {
                guard let target = renameTarget else { return }
                let newName = renameText
                renameTarget = nil
                Task { await rename(target, to: newName) }
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        } message: {
            if let target = renameTarget {
                Text("Rename “\(target.name)” on the PC.")
            }
        }
        .alert(
            deleteTarget.map { "Delete “\($0.name)”?" } ?? "",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                Task { await delete(target) }
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            if let target = deleteTarget {
                Text(target.isDir
                     ? "The folder and everything inside it will be removed from the PC. This cannot be undone."
                     : "The file will be removed from the PC. This cannot be undone.")
            }
        }
        .sheet(item: $moveTarget) { entry in
            MoveDestinationView(item: entry) {
                statusMessage = "Moved \(entry.name)."
                Task { await load() }
            }
        }
        .sheet(isPresented: $showDiskUsage) {
            DiskUsageView(startPath: listing?.path)
        }
        .alert("New folder", isPresented: $showNewFolderPrompt) {
            TextField("Folder name", text: $newFolderName)
                .autocorrectionDisabled()
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await createFolder(named: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates the folder inside the one you're viewing.")
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScannerView(
                onFinish: { scan in
                    showScanner = false
                    handleScan(scan)
                },
                onCancel: { showScanner = false },
                onFailure: { message in
                    showScanner = false
                    errorMessage = message
                }
            )
            .ignoresSafeArea()
        }
        .alert("Name the scan", isPresented: $showScanNamePrompt) {
            TextField("File name", text: $scanName)
                .autocorrectionDisabled()
            Button("Upload") {
                let name = scanName.trimmingCharacters(in: .whitespacesAndNewlines)
                let data = pendingScan
                pendingScan = nil
                guard let data, !name.isEmpty else { return }
                Task { await uploadScan(data, named: name) }
            }
            Button("Cancel", role: .cancel) { pendingScan = nil }
        } message: {
            Text("Saved as a PDF in this folder on the PC without replacing an existing file.")
        }
    }

    private func startScanner() {
        if VNDocumentCameraViewController.isSupported {
            showScanner = true
        } else {
            errorMessage = "Document scanning isn't available on this device."
        }
    }

    private func handleScan(_ scan: VNDocumentCameraScan) {
        let document = PDFDocument()
        for index in 0..<scan.pageCount {
            let image = scan.imageOfPage(at: index)
            if let page = PDFPage(image: image) {
                document.insert(page, at: document.pageCount)
            }
        }
        guard let data = document.dataRepresentation(), !data.isEmpty else {
            errorMessage = "Could not build a PDF from the scan."
            return
        }
        pendingScan = data
        scanName = "Scan \(Self.timestamp())"
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if pendingScan != nil {
                showScanNamePrompt = true
            }
        }
    }

    private func uploadScan(_ data: Data, named rawName: String) async {
        guard let folder = listing?.path else { return }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = trimmed.lowercased().hasSuffix(".pdf") ? trimmed : trimmed + ".pdf"
        isUploading = true
        statusMessage = nil
        defer { isUploading = false }
        do {
            let saved = try await app.uploadFile(name: fileName, folder: folder, data: data, unique: true)
            statusMessage = "Uploaded \(saved) to this folder."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var uploadButton: some View {
        Button {
            showUploadOptions = true
        } label: {
            HStack(spacing: 10) {
                if isUploading {
                    ProgressView()
                        .tint(Theme.green)
                } else {
                    Image(systemName: "arrow.up.circle")
                        .font(.title3)
                }
                Text(isUploading ? "Uploading…" : "Upload to this folder")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(Theme.green)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.green.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
        .disabled(isUploading || listing == nil)
    }

    private var diskUsageButton: some View {
        Button {
            showDiskUsage = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chart.pie")
                    .font(.title3)
                Text("Disk usage")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(Theme.cyan)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.cyan.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
        .disabled(listing == nil)
    }

    private func uploadPhoto(_ item: PhotosPickerItem) async {
        guard let folder = listing?.path else { return }
        statusMessage = nil
        isUploading = true
        defer {
            isUploading = false
            uploadItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "Could not read that photo."
                return
            }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = "Photo-\(Self.timestamp()).\(ext)"
            let saved = try await app.uploadFile(name: name, folder: folder, data: data)
            statusMessage = "Uploaded \(saved) to this folder."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadPickedFile(_ url: URL) async {
        guard let folder = listing?.path else { return }
        statusMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        isUploading = true
        defer { isUploading = false }
        do {
            let data = try Data(contentsOf: url)
            let saved = try await app.uploadFile(name: url.lastPathComponent, folder: folder, data: data)
            statusMessage = "Uploaded \(saved) to this folder."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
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
        .contextMenu {
            if entry.isDir {
                Button {
                    Task { await downloadZip(entry) }
                } label: {
                    Label("Download as zip", systemImage: "doc.zipper")
                }
            }
            Button {
                renameText = entry.name
                renameTarget = entry
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                moveTarget = entry
            } label: {
                Label("Move", systemImage: "folder")
            }
            Button(role: .destructive) {
                deleteTarget = entry
            } label: {
                Label("Delete", systemImage: "trash")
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
            if entry.isMedia {
                guard let link = app.fileDownloadURL(path: entry.path) else {
                    errorMessage = "No PC is configured."
                    return
                }
                mediaPreview = MediaPreviewPayload(
                    name: entry.name,
                    url: link.url,
                    token: link.token,
                    isVideo: entry.isVideo
                )
                return
            }
            if entry.isPDF {
                let data = try await app.downloadFile(path: entry.path)
                guard let document = PDFDocument(data: data) else {
                    errorMessage = "The PC sent a PDF the app couldn't read."
                    return
                }
                pdfPreview = PDFPreviewPayload(name: entry.name, document: document)
                return
            }
            if entry.isText {
                let preview = try await app.previewTextFile(path: entry.path)
                textPreview = TextPreviewPayload(
                    name: entry.name,
                    path: entry.path,
                    text: preview.text,
                    size: preview.size,
                    truncated: preview.truncated
                )
                return
            }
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

    private func rename(_ entry: FileEntry, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != entry.name else { return }
        busyFile = entry.path
        defer { busyFile = nil }
        do {
            _ = try await app.renameFile(path: entry.path, newName: trimmed)
            statusMessage = "Renamed to \(trimmed)."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ entry: FileEntry) async {
        busyFile = entry.path
        defer { busyFile = nil }
        do {
            _ = try await app.deleteFile(path: entry.path)
            statusMessage = "Deleted \(entry.name)."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createFolder(named name: String) async {
        guard let folder = listing?.path else { return }
        do {
            let created = try await app.createFolder(name: name, in: folder)
            statusMessage = "Created folder \(created)."
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func downloadZip(_ entry: FileEntry) async {
        busyFile = entry.path
        defer { busyFile = nil }
        do {
            let data = try await app.downloadFile(path: entry.path, timeout: 300)
            let url = try writeTempFile(data, name: "\(entry.name).zip")
            sharePayload = SharePayload(url: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Picks a destination folder inside the file roots and moves an item there.
private struct MoveDestinationView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: FileEntry
    let onMoved: () -> Void

    @State private var currentPath: String?
    @State private var listing: FileListing?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var isMoving = false

    var body: some View {
        NavigationStack {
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

                        if let listing {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(Theme.cyan)
                                Text(listing.path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Theme.dimText)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 4)

                            if let parent = listing.parent {
                                Button {
                                    currentPath = parent
                                    Task { await load() }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "arrow.up")
                                        Text("Up one level")
                                            .font(.subheadline.weight(.semibold))
                                        Spacer()
                                    }
                                    .foregroundStyle(Theme.cyan)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(Theme.cyan.opacity(0.12))
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            let folders = listing.entries.filter(\.isDir)
                            if folders.isEmpty {
                                Text("No subfolders here — you can still move it into this folder.")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.dimText)
                                    .padding(.top, 20)
                            } else {
                                ForEach(folders) { folder in
                                    Button {
                                        currentPath = folder.path
                                        Task { await load() }
                                    } label: {
                                        folderRow(folder)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else if isLoading {
                            ProgressView()
                                .tint(Theme.cyan)
                                .padding(.top, 60)
                        }
                    }
                    .padding(16)
                }
                .refreshable { await load() }
            }
            .navigationTitle("Move “\(item.name)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await moveHere() }
                    } label: {
                        if isMoving {
                            ProgressView().tint(Theme.cyan)
                        } else {
                            Text("Move Here")
                                .foregroundStyle(Theme.cyan)
                        }
                    }
                    .disabled(isMoving || listing == nil)
                }
            }
            .task { await load() }
        }
        .preferredColorScheme(.dark)
    }

    private func folderRow(_ entry: FileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.title3)
                .foregroundStyle(Theme.cyan)
                .frame(width: 28)
            Text(entry.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.dimText)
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

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let result = try await app.fileListing(path: currentPath)
            listing = result
            currentPath = result.path
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func moveHere() async {
        guard let destination = listing?.path else { return }
        isMoving = true
        errorMessage = nil
        defer { isMoving = false }
        do {
            _ = try await app.moveFile(path: item.path, destination: destination)
            onMoved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Search results across the agent's configured file roots.
private struct SearchResultsView: View {
    @Environment(AppState.self) private var app
    let query: String
    let mode: FileSearchMode

    @State private var items: [SearchResult] = []
    @State private var truncated = false
    @State private var errorMessage: String?
    @State private var isSearching = false
    @State private var busyFile: String?
    @State private var preview: PreviewPayload?
    @State private var textPreview: TextPreviewPayload?
    @State private var pdfPreview: PDFPreviewPayload?
    @State private var mediaPreview: MediaPreviewPayload?
    @State private var sharePayload: SharePayload?
    @AppStorage("pc.commander.fileSortKey") private var sortKey: FileSortKey = .name
    @AppStorage("pc.commander.fileSortAscending") private var sortAscending = true

    private var sortedItems: [SearchResult] {
        sortedFiles(items, key: sortKey, ascending: sortAscending)
    }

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

                    if isSearching && items.isEmpty {
                        ProgressView()
                            .tint(Theme.cyan)
                            .padding(.top, 60)
                    } else if items.isEmpty && !isSearching {
                        Text(mode == .content
                             ? "No text files contain “\(query)”"
                             : "No matches for “\(query)”")
                            .font(.footnote)
                            .foregroundStyle(Theme.dimText)
                            .padding(.top, 60)
                    } else {
                        if truncated {
                            Text(mode == .content
                                 ? "Showing the first \(items.count) matches — try a more specific word or narrow the file roots."
                                 : "Showing the first \(items.count) matches — type more of the name to narrow it down.")
                                .font(.caption)
                                .foregroundStyle(Theme.dimText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(sortedItems) { item in
                            row(item)
                        }
                    }
                }
                .padding(16)
            }
            .refreshable { await search() }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(mode.rawValue)|\(query)") {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await search()
        }
        .navigationDestination(for: String.self) { next in
            FolderView(path: next)
        }
        .sheet(item: $preview) { payload in
            ImagePreviewView(name: payload.name, image: payload.image, url: payload.url)
        }
        .sheet(item: $textPreview) { payload in
            TextPreviewView(payload: payload)
        }
        .sheet(item: $pdfPreview) { payload in
            PDFPreviewView(name: payload.name, document: payload.document)
        }
        .sheet(item: $mediaPreview) { payload in
            MediaPlayerView(payload: payload)
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: [payload.url])
        }
    }

    private func row(_ item: SearchResult) -> some View {
        HStack(spacing: 10) {
            Group {
                if item.isDir {
                    NavigationLink(value: item.path) {
                        rowContent(item)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task { await openFile(item) }
                    } label: {
                        rowContent(item)
                    }
                    .buttonStyle(.plain)
                }
            }
            if !item.isDir {
                NavigationLink(value: item.folder) {
                    Image(systemName: "folder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
                        .frame(width: 34, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.cyan.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open the folder \(item.folder)")
            }
        }
    }

    private func rowContent(_ item: SearchResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(item))
                .font(.title3)
                .foregroundStyle(item.isDir ? Theme.cyan : (item.isImage ? Theme.blue : Theme.dimText))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(item.folder)
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if mode == .content, let snippet = item.snippet, !snippet.isEmpty {
                    highlightedLine(snippet, query: query, baseColor: Theme.dimText)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                    if let line = item.line {
                        Text("Line \(line) · \(detailText(item))")
                            .font(.caption2)
                            .foregroundStyle(Theme.dimText)
                    }
                } else {
                    Text(detailText(item))
                        .font(.caption)
                        .foregroundStyle(Theme.dimText)
                }
            }
            Spacer(minLength: 8)
            if busyFile == item.path {
                ProgressView()
                    .tint(Theme.cyan)
            } else if item.isDir {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.dimText)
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

    private func iconName(_ item: SearchResult) -> String {
        if item.isDir { return "folder.fill" }
        if item.isImage { return "photo" }
        return "doc"
    }

    private func detailText(_ item: SearchResult) -> String {
        if item.isDir { return "Folder" }
        let date = Date(timeIntervalSince1970: item.modified)
        return "\(Fmt.bytes(item.size)) · \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        do {
            let result = try await app.searchFiles(query: trimmed, mode: mode.rawValue)
            items = result.items
            truncated = result.truncated
        } catch {
            if Task.isCancelled { return }
            errorMessage = error.localizedDescription
        }
    }

    private func openFile(_ item: SearchResult) async {
        busyFile = item.path
        defer { busyFile = nil }
        do {
            if item.isMedia {
                guard let link = app.fileDownloadURL(path: item.path) else {
                    errorMessage = "No PC is configured."
                    return
                }
                mediaPreview = MediaPreviewPayload(
                    name: item.name,
                    url: link.url,
                    token: link.token,
                    isVideo: item.isVideo
                )
                return
            }
            if item.isPDF {
                let data = try await app.downloadFile(path: item.path)
                guard let document = PDFDocument(data: data) else {
                    errorMessage = "The PC sent a PDF the app couldn't read."
                    return
                }
                pdfPreview = PDFPreviewPayload(name: item.name, document: document)
                return
            }
            if item.isText {
                let preview = try await app.previewTextFile(path: item.path)
                textPreview = TextPreviewPayload(
                    name: item.name,
                    path: item.path,
                    text: preview.text,
                    size: preview.size,
                    truncated: preview.truncated,
                    highlight: mode == .content ? query : nil,
                    line: mode == .content ? item.line : nil
                )
                return
            }
            let data = try await app.downloadFile(path: item.path)
            let url = try writeTempFile(data, name: item.name)
            if item.isImage, let image = UIImage(data: data) {
                preview = PreviewPayload(name: item.name, image: image, url: url)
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

/// Colors every occurrence of query in a line like the match highlight.
private func highlightedLine(_ line: String, query: String?, baseColor: Color) -> Text {
    guard let query, !query.isEmpty else {
        return Text(line).foregroundStyle(baseColor)
    }
    var result = Text("")
    var remainder = line[...]
    while let range = remainder.range(of: query, options: .caseInsensitive) {
        result = result + Text(String(remainder[..<range.lowerBound])).foregroundStyle(baseColor)
        result = result + Text(String(remainder[range])).foregroundStyle(Theme.amber).bold()
        remainder = remainder[range.upperBound...]
    }
    result = result + Text(String(remainder)).foregroundStyle(baseColor)
    return result
}

private struct PreviewPayload: Identifiable {
    let id = UUID()
    let name: String
    let image: UIImage
    let url: URL
}

private struct TextPreviewPayload: Identifiable {
    let id = UUID()
    let name: String
    let path: String
    let text: String
    let size: Double
    let truncated: Bool
    /// Set when opened from a content search: the word to highlight and the 1-based line.
    var highlight: String? = nil
    var line: Int? = nil
}

private struct PDFPreviewPayload: Identifiable {
    let id = UUID()
    let name: String
    let document: PDFDocument
}

private struct MediaPreviewPayload: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
    let token: String
    let isVideo: Bool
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

private struct TextPreviewView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let payload: TextPreviewPayload

    @State private var isEditing = false
    @State private var draft = ""
    @State private var savedText: String?
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var savedMessage: String?

    private var shownText: String { savedText ?? payload.text }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                if isEditing {
                    TextEditor(text: $draft)
                        .font(.system(.caption, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(.white)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(10)
                        .background(Theme.card)
                        .padding(8)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        previewText
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .navigationTitle(payload.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isEditing {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            saveError = nil
                            isEditing = false
                        }
                        .foregroundStyle(Theme.cyan)
                        .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSaving {
                            ProgressView()
                                .tint(Theme.cyan)
                        } else {
                            Button("Save") {
                                Task { await save() }
                            }
                            .foregroundStyle(Theme.cyan)
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                            .foregroundStyle(Theme.cyan)
                    }
                    if !payload.truncated {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Edit") {
                                draft = shownText
                                saveError = nil
                                savedMessage = nil
                                isEditing = true
                            }
                            .foregroundStyle(Theme.cyan)
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func save() async {
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            let result = try await app.saveTextFile(path: payload.path, text: draft)
            savedText = draft
            savedMessage = "Saved to the PC. Backup kept as \(result.backup ?? "\(payload.name).bak")."
            isEditing = false
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// The file text, with the search word highlighted and the hit's line marked.
    private var previewText: Text {
        guard let highlight = payload.highlight, !highlight.isEmpty else {
            return Text(shownText).foregroundStyle(.white)
        }
        let lines = shownText.components(separatedBy: "\n")
        var result = Text("")
        for (index, lineText) in lines.enumerated() {
            let number = index + 1
            let isHit = payload.line == number
            let numberText = String(format: "%4d  ", number)
            result = result + Text(numberText).foregroundStyle(isHit ? Theme.amber : Theme.dimText)
            result = result + highlightedLine(lineText, query: highlight, baseColor: isHit ? .white : .white.opacity(0.85))
            if index < lines.count - 1 { result = result + Text("\n") }
        }
        return result
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let savedMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.green)
                    Text(savedMessage)
                        .font(.caption)
                        .foregroundStyle(Theme.green)
                }
            }
            if let saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(Theme.red)
            }
            HStack {
                Text(isEditing ? "Editing" : Fmt.bytes(payload.size))
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
                if let line = payload.line, !isEditing {
                    Text("· Match on line \(line)")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                }
                Spacer()
                if payload.truncated && !isEditing {
                    Text("Showing the first \(Fmt.bytes(Double(payload.text.utf8.count)))")
                        .font(.caption)
                        .foregroundStyle(Theme.amber)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
    }
}

private struct PDFPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let document: PDFDocument

    @State private var pageNumber = 1

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                PDFKitView(document: document)
            }
            .safeAreaInset(edge: .bottom) { footer }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged)) { notification in
                guard let view = notification.object as? PDFView,
                      let page = view.currentPage else { return }
                let index = document.index(for: page) + 1
                if index >= 1 { pageNumber = index }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var footer: some View {
        HStack {
            Text("Page \(pageNumber) of \(max(1, document.pageCount))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.dimText)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.card)
    }
}

private struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .horizontal
        view.usePageViewController(true, withViewOptions: nil)
        view.backgroundColor = UIColor(red: 0.039, green: 0.055, blue: 0.090, alpha: 1)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document !== document {
            uiView.document = document
        }
    }
}

/// Streams a media file from the PC and plays it with play/pause and a scrubber.
private struct MediaPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    let payload: MediaPreviewPayload
    @State private var model: MediaPlayerModel
    @State private var scrubValue: Double = 0
    @State private var scrubbing = false

    init(payload: MediaPreviewPayload) {
        self.payload = payload
        _model = State(initialValue: MediaPlayerModel(url: payload.url, token: payload.token))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if payload.isVideo {
                        VideoSurface(player: model.player)
                            .background(Color.black)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "waveform")
                                .font(.system(size: 64))
                                .foregroundStyle(Theme.cyan)
                            Text(payload.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    controls
                }
            }
            .navigationTitle(payload.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.play() }
        .onDisappear { model.stop() }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let error = model.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.red)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Text(timeText(scrubValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { scrubValue },
                        set: { scrubValue = $0 }
                    ),
                    in: 0...max(model.duration, 0.01),
                    onEditingChanged: { editing in
                        if editing {
                            scrubbing = true
                        } else {
                            scrubbing = false
                            model.seek(to: scrubValue)
                        }
                    }
                )
                .tint(Theme.cyan)
                .disabled(model.duration <= 0)
                .accessibilityLabel("Playback position")
                Text(timeText(model.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
                    .frame(width: 48, alignment: .trailing)
            }
            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Theme.cyan)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
        }
        .padding(16)
        .background(Theme.card)
        .onChange(of: model.currentTime) { _, newValue in
            if !scrubbing { scrubValue = newValue }
        }
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

@MainActor
@Observable
private final class MediaPlayerModel {
    let player: AVPlayer
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    var error: String?

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false

    init(url: URL, token: String) {
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["X-PC-Token": token],
        ])
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.error = nil
                    let seconds = item.duration.seconds
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                case .failed:
                    self.isPlaying = false
                    self.error = item.error?.localizedDescription
                        ?? "The PC sent a file the player couldn't open."
                default:
                    break
                }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.currentTime = seconds }
                if let total = self.player.currentItem?.duration.seconds, total.isFinite, total > 0 {
                    self.duration = total
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                self.currentTime = 0
                self.player.seek(to: .zero)
            }
        }
    }

    /// Set by the view while the scrubber is held, so time ticks don't fight it.
    @ObservationIgnored var scrubbingNow = false

    func play() {
        guard !started else { return }
        started = true
        player.play()
        isPlaying = true
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if let item = player.currentItem, item.duration.seconds.isFinite,
               currentTime >= item.duration.seconds - 0.1 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play()
        }
        isPlaying.toggle()
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, max(duration, 0)))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    func stop() {
        player.pause()
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        statusObservation = nil
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
        }
        endObserver = nil
    }
}

private struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The iPhone document scanner: captures and reviews pages, then hands the scan back.
private struct DocumentScannerView: UIViewControllerRepresentable {
    let onFinish: (VNDocumentCameraScan) -> Void
    let onCancel: () -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let parent: DocumentScannerView

        init(_ parent: DocumentScannerView) {
            self.parent = parent
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.onFinish(scan)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onFailure(error.localizedDescription)
        }
    }
}
