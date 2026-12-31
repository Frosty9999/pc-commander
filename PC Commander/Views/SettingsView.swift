//
//  SettingsView.swift
//  PC Commander
//

import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var editing = false
    @State private var copiedToken = false
    @State private var shortcutEditor: ShortcutEditor?
    @State private var pendingRemoval: ShortcutRemoval?
    @State private var shortcutError: String?
    @State private var showStartup = false
    @State private var showAgentUpdateConfirm = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        connectionCard
                        compatibilityCard
                        accentCard
                        shortcutsCard
                        startupCard
                        agentHelpCard
                        if let info = app.serverInfo {
                            serverCard(info)
                        }
                        Button(role: .destructive) {
                            Task {
                                app.disconnect()
                                app.address = ""
                                app.token = ""
                            }
                        } label: {
                            Text("Forget this PC")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.red)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: app.isReachable) {
                await loadShortcuts()
                if app.isReachable {
                    app.refreshConfig()
                    await app.checkAgentUpdate()
                }
            }
            .alert("Update the PC's agent?", isPresented: $showAgentUpdateConfirm) {
                Button("Update") {
                    Task { await app.updateAgent() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let info = app.agentUpdateInfo {
                    Text("The PC downloads version \(info.latest) (it has \(info.current)) and restarts the agent. The app reconnects in a few seconds.")
                }
            }
            .sheet(isPresented: $editing) {
                EditConnectionView()
            }
            .sheet(item: $shortcutEditor) { editor in
                ShortcutEditorView(editor: editor)
            }
            .sheet(isPresented: $showStartup) {
                StartupView()
            }
            .confirmationDialog(
                pendingRemoval.map { "Remove \($0.name)?" } ?? "",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let item = pendingRemoval {
                    Button("Remove", role: .destructive) {
                        pendingRemoval = nil
                        Task { await removeShortcut(item) }
                    }
                    Button("Cancel", role: .cancel) { pendingRemoval = nil }
                }
            } message: {
                if let item = pendingRemoval {
                    Text("The button disappears from Controls. The app or command on the PC is not changed.")
                }
            }
        }
    }

    private var connectionCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionLabel("Connection")
                    Spacer()
                    Button("Edit") { editing = true }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
                }
                row("Address", app.address, mono: true)
                Divider().overlay(Theme.cardStroke)
                HStack {
                    Text("Token").foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(String(repeating: "•", count: 12))
                        .monospaced()
                    Button {
                        UIPasteboard.general.string = app.token
                        copiedToken = true
                    } label: {
                        Image(systemName: copiedToken ? "checkmark" : "doc.on.doc")
                    }
                    .foregroundStyle(Theme.cyan)
                }
                .font(.subheadline)
                Divider().overlay(Theme.cardStroke)
                HStack {
                    Text("Status").foregroundStyle(Theme.dimText)
                    Spacer()
                    Text(app.isReachable ? "Connected" : "Offline")
                        .foregroundStyle(app.isReachable ? Theme.green : Theme.red)
                        .fontWeight(.semibold)
                }
                .font(.subheadline)
            }
        }
    }

    // MARK: - Compatibility

    /// The app's expected agent version, shown only to explain an update.
    private static let expectedAgentVersion = "1.3"

    private var compatibilityCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionLabel("Agent")
                    Spacer()
                    if app.isReachable {
                        Text(compatibilityTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(compatibilityColor)
                    }
                }

                if !app.isReachable {
                    Text("Connect to the PC to check which agent version is installed.")
                        .font(.footnote)
                        .foregroundStyle(Theme.dimText)
                } else {
                    row("Version", agentVersionText, mono: true)
                    Divider().overlay(Theme.cardStroke)
                    row("Features reported", featureCountText, mono: false)
                    if let info = app.serverInfo, let features = info.features, !features.isEmpty {
                        Divider().overlay(Theme.cardStroke)
                        Text(features.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.dimText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if compatibilityNeedsUpdate {
                        Divider().overlay(Theme.cardStroke)
                        Text("Some features need a newer agent. Run the one-line setup command below on the PC to update it — your pairing token and settings are kept.")
                            .font(.footnote)
                            .foregroundStyle(Theme.amber)
                    } else if app.serverInfo?.version == nil {
                        Divider().overlay(Theme.cardStroke)
                        Text("This agent doesn't report its version, so newer features may be missing. Run the setup command below on the PC to update it.")
                            .font(.footnote)
                            .foregroundStyle(Theme.dimText)
                    }
                    Divider().overlay(Theme.cardStroke)
                    agentUpdateSection
                }
            }
        }
    }

    // MARK: - Agent update

    @ViewBuilder
    private var agentUpdateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let info = app.agentUpdateInfo {
                row("Latest on GitHub", info.latest, mono: true)
            }
            if app.isUpdatingAgent {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(Theme.cyan)
                    Text("Updating the agent…")
                        .font(.footnote)
                        .foregroundStyle(Theme.dimText)
                }
            } else if let info = app.agentUpdateInfo, info.available {
                Button {
                    showAgentUpdateConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Update agent to \(info.latest)")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.cyan.opacity(0.15))
                    )
                    .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
                .disabled(!app.isReachable || app.isUpdatingAgent)
            } else if app.isCheckingAgentUpdate {
                Text("Checking GitHub for a newer agent…")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            } else if let info = app.agentUpdateInfo {
                Text("The agent is up to date (version \(info.current)).")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            } else if let error = app.agentUpdateError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.amber)
                Button {
                    Task { await app.checkAgentUpdate() }
                } label: {
                    Label("Check again", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
            }
            if app.agentUpdateInfo != nil, let error = app.agentUpdateError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.amber)
            }
            if let message = app.agentUpdateMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.green)
            }
        }
    }

    private var compatibilityNeedsUpdate: Bool {
        guard let version = app.serverInfo?.version else { return false }
        return version.compare(Self.expectedAgentVersion, options: .numeric) == .orderedAscending
    }

    private var compatibilityTitle: String {
        guard let version = app.serverInfo?.version else { return "Unknown" }
        return compatibilityNeedsUpdate ? "Older than app" : "Up to date"
    }

    private var compatibilityColor: Color {
        if compatibilityNeedsUpdate { return Theme.amber }
        return app.serverInfo?.version == nil ? Theme.dimText : Theme.green
    }

    private var agentVersionText: String {
        guard let info = app.serverInfo, let version = info.version, !version.isEmpty else {
            return "Unknown (older agent)"
        }
        return version
    }

    private var featureCountText: String {
        guard let info = app.serverInfo, let features = info.features else {
            return "Not reported (older agent)"
        }
        return "\(features.count) features"
    }

    // MARK: - Accent color

    private var accentCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Accent color")
                HStack(spacing: 16) {
                    ForEach(AccentChoice.allCases) { choice in
                        Button {
                            AccentTheme.shared.choice = choice
                        } label: {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white, lineWidth: 2)
                                        .padding(-4)
                                        .opacity(AccentTheme.shared.choice == choice ? 1 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.title)
                        .accessibilityAddTraits(
                            AccentTheme.shared.choice == choice ? .isSelected : []
                        )
                    }
                    Spacer(minLength: 0)
                }
                Text("Recolors buttons, sliders, highlights and chart lines.")
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    // MARK: - Launch buttons

    private var shortcutsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionLabel("Launch buttons")
                    Spacer()
                    Menu {
                        Button {
                            shortcutEditor = ShortcutEditor(mode: .add(kind: "app"))
                        } label: {
                            Label("Add app", systemImage: "app.badge")
                        }
                        Button {
                            shortcutEditor = ShortcutEditor(mode: .add(kind: "command"))
                        } label: {
                            Label("Add command", systemImage: "terminal")
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.cyan)
                    }
                    .disabled(!app.isReachable)
                }

                if app.shortcuts.apps.isEmpty && app.shortcuts.commands.isEmpty {
                    Text("No launch buttons yet. Add an app or a command and it appears on the Controls tab.")
                        .font(.footnote)
                        .foregroundStyle(Theme.dimText)
                }

                if !app.shortcuts.apps.isEmpty {
                    Text("Apps")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    ForEach(app.shortcuts.apps) { item in
                        shortcutRow(item, kind: "app", icon: "app.badge", color: Theme.cyan)
                    }
                }

                if !app.shortcuts.commands.isEmpty {
                    Text("Commands")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.dimText)
                    ForEach(app.shortcuts.commands) { item in
                        shortcutRow(item, kind: "command", icon: "terminal.fill", color: Theme.green)
                    }
                }

                if let shortcutError {
                    Text(shortcutError)
                        .font(.caption)
                        .foregroundStyle(Theme.red)
                }
            }
        }
    }

    private func shortcutRow(_ item: ShortcutItem, kind: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                Text(item.target)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.dimText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                shortcutEditor = ShortcutEditor(mode: .rename(kind: kind, oldName: item.name))
            } label: {
                Image(systemName: "pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rename \(item.name)")
            Button {
                pendingRemoval = ShortcutRemoval(kind: kind, name: item.name)
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.red)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.name)")
        }
        .padding(.vertical, 4)
    }

    private func loadShortcuts() async {
        guard app.isReachable else { return }
        do {
            try await app.fetchShortcuts()
            shortcutError = nil
        } catch {
            shortcutError = error.localizedDescription
        }
    }

    private func removeShortcut(_ item: ShortcutRemoval) async {
        do {
            try await app.updateShortcut(["op": "remove", "kind": item.kind, "name": item.name])
            shortcutError = nil
        } catch {
            shortcutError = error.localizedDescription
        }
    }

    private var startupCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("Startup apps")
                Text("See the programs Windows starts at login and disable or re-enable them.")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
                Button {
                    showStartup = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "rocket")
                        Text("Manage startup apps")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.cyan.opacity(0.15))
                    )
                    .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
                .disabled(!app.isReachable)
            }
        }
    }

    private var agentHelpCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Running the agent", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
                Text("On the PC, click Start, type PowerShell and press Enter, then paste:")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
                Text("irm https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server/setup.ps1 | iex")
                    .font(.footnote.monospaced())
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
                Text("That downloads the agent, installs Python if it is missing, and starts it. The window prints the address and token. Away from home, use the PC's Tailscale Funnel https address, or its 100.x.x.x address with Tailscale on both devices.")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    private func serverCard(_ info: ServerInfo) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("PC")
                row("Host", info.host, mono: false)
                Divider().overlay(Theme.cardStroke)
                row("Allowed apps", info.apps.isEmpty ? "None configured" : info.apps.joined(separator: ", "), mono: false)
                Divider().overlay(Theme.cardStroke)
                row("Allowed commands", info.commands.isEmpty ? "None configured" : info.commands.joined(separator: ", "), mono: false)
            }
        }
    }

    private func row(_ title: String, _ value: String, mono: Bool) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(Theme.dimText)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .font(mono ? .subheadline.monospaced() : .subheadline)
        }
        .font(.subheadline)
    }
}

/// A launch app or command being added or renamed.
private struct ShortcutEditor: Identifiable {
    enum Mode {
        case add(kind: String)
        case rename(kind: String, oldName: String)
    }

    let id = UUID()
    let mode: Mode
}

private struct ShortcutRemoval: Identifiable {
    let kind: String
    let name: String

    var id: String { kind + ":" + name }
}

/// Add a launch app/command or rename an existing one.
private struct ShortcutEditorView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let editor: ShortcutEditor

    @State private var kind = "app"
    @State private var name = ""
    @State private var target = ""
    @State private var saving = false
    @State private var errorMessage: String?

    private var isRename: Bool {
        if case .rename = editor.mode { return true }
        return false
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty { return false }
        if isRename { return true }
        return !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                Form {
                    if !isRename {
                        Section("Type") {
                            Picker("Type", selection: $kind) {
                                Text("App").tag("app")
                                Text("Command").tag("command")
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                    Section(isRename ? "New name" : "Name") {
                        TextField("Shown on the Controls tab", text: $name)
                            .autocorrectionDisabled()
                    }
                    if !isRename {
                        Section(kind == "app" ? "App path" : "Command line") {
                            TextField(
                                kind == "app" ? "C:\\Program Files\\App\\app.exe" : "ipconfig /flushdns",
                                text: $target
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
                    }
                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .foregroundStyle(Theme.red)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(isRename ? "Rename" : "Add launch button")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        Task { await save() }
                    }
                    .disabled(saving || !canSave)
                    .foregroundStyle(Theme.cyan)
                }
            }
            .onAppear {
                switch editor.mode {
                case .add(let k):
                    kind = k
                case .rename(_, let oldName):
                    name = oldName
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func save() async {
        saving = true
        errorMessage = nil
        defer { saving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch editor.mode {
            case .add:
                try await app.updateShortcut([
                    "op": "add",
                    "kind": kind,
                    "name": trimmedName,
                    "target": target.trimmingCharacters(in: .whitespacesAndNewlines),
                ])
            case .rename(let k, let oldName):
                try await app.updateShortcut([
                    "op": "rename",
                    "kind": k,
                    "old_name": oldName,
                    "new_name": trimmedName,
                ])
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Edit the address and token without leaving Settings.
struct EditConnectionView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                Form {
                    Section("PC address") {
                        TextField("100.64.0.5:8765", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.body.monospaced())
                    }
                    Section("Pairing token") {
                        TextField("from the agent window", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    }
                    if let result {
                        Section {
                            Text(result)
                                .foregroundStyle(result.hasPrefix("Connected") ? Theme.green : Theme.red)
                        }
                    }
                    Section {
                        Button {
                            Task {
                                testing = true
                                app.address = address
                                app.token = token
                                let ok = await app.connect()
                                testing = false
                                if ok {
                                    result = "Connected to \(app.snapshot?.host ?? "PC")"
                                    try? await Task.sleep(nanoseconds: 500_000_000)
                                    dismiss()
                                } else {
                                    result = app.lastError ?? "Could not reach the PC."
                                }
                            }
                        } label: {
                            HStack {
                                if testing { ProgressView() }
                                Text(testing ? "Testing…" : "Save & test")
                            }
                        }
                        .disabled(address.isEmpty || token.isEmpty || testing)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                address = app.address
                token = app.token
            }
        }
        .preferredColorScheme(.dark)
    }
}
