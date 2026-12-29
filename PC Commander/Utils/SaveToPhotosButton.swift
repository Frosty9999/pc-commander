//
//  SaveToPhotosButton.swift
//  PC Commander
//

import Photos
import SwiftUI
import UIKit

enum PhotoSaveError: LocalizedError {
    case denied
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .denied:
            return "Photos access is off. Allow adding photos in Settings to save screenshots."
        case .failed(let message):
            return message
        }
    }
}

enum PhotoSaver {
    /// Adds the image to the photo library, asking for permission the first time.
    static func save(_ image: UIImage) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.denied
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: PhotoSaveError.failed(
                        error?.localizedDescription ?? "Could not save the screenshot to Photos."))
                }
            }
        }
    }
}

/// Toolbar button that saves an image to the Photos library, showing a
/// checkmark when it worked and an alert when it didn't.
struct SaveToPhotosButton: View {
    let image: UIImage
    @State private var isSaving = false
    @State private var saved = false
    @State private var errorMessage: String?

    var body: some View {
        Button {
            Task { await save() }
        } label: {
            if isSaving {
                ProgressView()
            } else if saved {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.green)
            } else {
                Image(systemName: "photo.badge.plus")
                    .foregroundStyle(Theme.cyan)
            }
        }
        .disabled(isSaving)
        .accessibilityLabel(saved ? "Saved to Photos" : "Save to Photos")
        .alert("Couldn't save to Photos", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await PhotoSaver.save(image)
            saved = true
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            saved = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
