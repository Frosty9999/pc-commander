//
//  ConnectView.swift
//  PC Commander
//

import SwiftUI

struct ConnectView: View {
    @Environment(AppState.self) private var app
    @State private var isTesting = false
    @State private var testResult: String?
    @FocusState private var focus: Field?

    private enum Field { case address, token }

    var body: some View {
        @Bindable var app = app
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 24) {
                    header

                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel("PC address")
                            TextField("100.64.0.5:8765", text: $app.address)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .focused($focus, equals: .address)
                                .font(.body.monospaced())
                                .submitLabel(.next)
                                .onSubmit { focus = .token }

                            Divider().overlay(Theme.cardStroke)

                            SectionLabel("Pairing token")
                            TextField("from the agent window", text: $app.token)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($focus, equals: .token)
                                .font(.body.monospaced())
                                .submitLabel(.done)
                                .onSubmit { Task { await test() } }

                            Text("Start the agent on your PC and copy the address and token it prints.")
                                .font(.footnote)
                                .foregroundStyle(Theme.dimText)
                        }
                    }

                    if let testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(testResult.hasPrefix("Connected") ? Theme.green : Theme.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().tint(Theme.background)
                            } else {
                                Image(systemName: "bolt.horizontal.circle.fill")
                            }
                            Text(isTesting ? "Connecting…" : "Connect")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.cyan)
                    .foregroundStyle(Theme.background)
                    .disabled(app.address.isEmpty || app.token.isEmpty || isTesting)

                    tailscaleNote
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(Theme.cyan)
                .padding(22)
                .background(
                    Circle()
                        .fill(Theme.cyan.opacity(0.12))
                        .overlay(Circle().stroke(Theme.cyan.opacity(0.25), lineWidth: 1))
                )
            Text("PC Commander")
                .font(.title.weight(.bold))
            Text("Live stats and control for your PC, from your phone.")
                .font(.subheadline)
                .foregroundStyle(Theme.dimText)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 28)
    }

    private var tailscaleNote: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("Works from anywhere", systemImage: "network")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
                Text("With Tailscale Funnel on the PC, enter its ts.net address above, starting with https. This iPhone then doesn't need Tailscale. With Tailscale on both devices, use the PC's 100.x.x.x address. On home Wi-Fi, the PC's 192.168.x.x address works too.")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            }
        }
    }

    private func test() async {
        isTesting = true
        testResult = nil
        defer { isTesting = false }
        let ok = await app.connect()
        if ok {
            testResult = "Connected to \(app.snapshot?.host ?? "PC")"
        } else {
            testResult = app.lastError ?? "Could not reach the PC."
        }
    }
}
