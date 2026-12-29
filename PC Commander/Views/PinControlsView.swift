//
//  PinControlsView.swift
//  PC Commander
//

import SwiftUI

/// Choose which Controls actions appear on Home, up to four, and reorder them.
struct PinControlsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    private var items: [ControlItem] { app.controlItems }

    private var pinnedItems: [ControlItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return app.pinnedControls.ids.compactMap { byID[$0] }
    }

    private var availableItems: [ControlItem] {
        items.filter { !app.pinnedControls.isPinned($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                List {
                    Section {
                        if pinnedItems.isEmpty {
                            Text("Nothing pinned yet. Pick up to four controls below.")
                                .font(.footnote)
                                .foregroundStyle(Theme.dimText)
                                .listRowBackground(Theme.card)
                        }
                        ForEach(pinnedItems) { item in
                            HStack(spacing: 12) {
                                Image(systemName: item.icon)
                                    .foregroundStyle(item.color)
                                    .frame(width: 24)
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button(role: .destructive) {
                                    app.pinnedControls.unpin(item.id)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(Theme.red)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Unpin \(item.title)")
                            }
                            .listRowBackground(Theme.card)
                        }
                        .onMove { offsets, destination in
                            app.pinnedControls.move(from: offsets, to: destination)
                        }
                    } header: {
                        Text("Pinned (\(app.pinnedControls.ids.count) of \(PinnedControlsStore.maximum))")
                    } footer: {
                        Text("Pinned controls appear on Home. Tap Edit, then drag a row to reorder.")
                            .foregroundStyle(Theme.dimText)
                    }

                    Section("Add a control") {
                        if availableItems.isEmpty {
                            Text("Everything is pinned.")
                                .font(.footnote)
                                .foregroundStyle(Theme.dimText)
                                .listRowBackground(Theme.card)
                        }
                        ForEach(availableItems) { item in
                            Button {
                                app.pinnedControls.pin(item.id)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: item.icon)
                                        .foregroundStyle(item.color)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                        if item.isLiveScreen {
                                            Text("Opens the live screen")
                                                .font(.caption2)
                                                .foregroundStyle(Theme.dimText)
                                        } else if item.needsConfirmation {
                                            Text("Asks before running")
                                                .font(.caption2)
                                                .foregroundStyle(Theme.dimText)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: app.pinnedControls.isFull ? "pin.slash" : "plus.circle")
                                        .foregroundStyle(app.pinnedControls.isFull ? Theme.dimText : Theme.cyan)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(app.pinnedControls.isFull)
                            .listRowBackground(Theme.card)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Pinned controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !pinnedItems.isEmpty {
                        EditButton()
                            .foregroundStyle(Theme.cyan)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
