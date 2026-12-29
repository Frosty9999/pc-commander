//
//  ScreenshotView.swift
//  PC Commander
//

import SwiftUI

/// Shows the latest capture of the PC's display.
struct ScreenshotView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                if let image = app.screenshot {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    Text("No screenshot yet")
                        .font(.footnote)
                        .foregroundStyle(Theme.dimText)
                }
            }
            .navigationTitle("PC display")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .confirmationAction) {
                    if let image = app.screenshot {
                        SaveToPhotosButton(image: image)
                    }
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
