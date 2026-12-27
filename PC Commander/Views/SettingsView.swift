//
//  SettingsView.swift
//  PC Commander
//

import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var editing = false
    @State private var copiedToken = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        connectionCard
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
            .sheet(isPresented: $editing) {
                EditConnectionView()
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
