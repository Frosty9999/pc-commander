//
//  LiveScreenView.swift
//  PC Commander
//

import SwiftUI
import UIKit

/// Watches the PC's display as it changes: one fresh capture every second
/// while the screen is open. A tap clicks where it lands on the PC's screen
/// and a drag moves the cursor along the screen.
struct LiveScreenView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var errorMessage: String?
    @State private var pointerError: String?
    @State private var lastUpdated: Date?
    @State private var triedFirstFrame = false

    @State private var dragStart: CGPoint?
    @State private var dragging = false
    @State private var lastMoveSent = Date.distantPast

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if let image {
                        GeometryReader { geo in
                            ZStack {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .allowsHitTesting(false)
                                Color.clear
                                    .contentShape(Rectangle())
                                    .gesture(pointerGesture(viewSize: geo.size, image: image))
                                    .accessibilityLabel("PC screen")
                                    .accessibilityHint("Tap to click, drag to move the cursor")
                            }
                        }
                        .background(Color.black)
                    } else {
                        placeholder
                    }

                    statusBar
                }
            }
            .navigationTitle("Live screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .confirmationAction) {
                    if let image {
                        SaveToPhotosButton(image: image)
                    }
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
            .task { await refreshLoop() }
        }
        .preferredColorScheme(.dark)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            if !triedFirstFrame {
                ProgressView()
                    .tint(Theme.cyan)
                Text("Connecting to the PC's display…")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            } else {
                Image(systemName: "display")
                    .font(.system(size: 42))
                    .foregroundStyle(Theme.dimText)
                Text(errorMessage ?? "No frame yet")
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let problem = errorMessage ?? pointerError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.amber)
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Theme.red)
                    .lineLimit(2)
            } else {
                Circle()
                    .fill(Theme.green)
                    .frame(width: 8, height: 8)
                    .shadow(color: Theme.green.opacity(0.8), radius: 4)
                Text("Live · tap to click · drag to move")
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
            }
            Spacer(minLength: 8)
            if let lastUpdated {
                Text(lastUpdated.formatted(.dateTime.hour().minute().second()))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.dimText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Theme.card)
    }

    // MARK: - Pointer control

    private func pointerGesture(viewSize: CGSize, image: UIImage) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil { dragStart = value.startLocation }
                guard let start = dragStart else { return }
                if !dragging
                    && hypot(value.location.x - start.x, value.location.y - start.y) > 12 {
                    dragging = true
                }
                guard dragging else { return }
                let now = Date()
                guard now.timeIntervalSince(lastMoveSent) > 0.06 else { return }
                lastMoveSent = now
                guard let point = screenPoint(value.location, in: viewSize, image: image) else { return }
                Task { await send(x: point.x, y: point.y, click: false) }
            }
            .onEnded { value in
                let wasDragging = dragging
                dragStart = nil
                dragging = false
                lastMoveSent = .distantPast
                guard !wasDragging else { return }
                guard let point = screenPoint(value.location, in: viewSize, image: image) else { return }
                Task { await send(x: point.x, y: point.y, click: true) }
            }
    }

    /// Maps a point in the fitted image view to a pixel on the PC's desktop,
    /// offset by the chosen display's position when the PC has several.
    private func screenPoint(_ location: CGPoint, in size: CGSize, image: UIImage) -> (x: Double, y: Double)? {
        guard size.width > 0, size.height > 0,
              image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        let fittedWidth = image.size.width * scale
        let fittedHeight = image.size.height * scale
        let originX = (size.width - fittedWidth) / 2
        let originY = (size.height - fittedHeight) / 2
        let fx = min(1, max(0, (location.x - originX) / fittedWidth))
        let fy = min(1, max(0, (location.y - originY) / fittedHeight))
        let frame = captureFrame(for: image)
        return (Double(frame.x) + Double(fx) * Double(frame.width),
                Double(frame.y) + Double(fy) * Double(frame.height))
    }

    /// The desktop rectangle of the display being captured.
    private func captureFrame(for image: UIImage) -> (x: Int, y: Int, width: Int, height: Int) {
        if let display = app.selectedDisplayInfo, display.width > 0, display.height > 0 {
            return (display.x, display.y, display.width, display.height)
        }
        if let screen = app.serverInfo?.screen, screen.width > 0, screen.height > 0 {
            return (0, 0, screen.width, screen.height)
        }
        // Older agents don't report the screen size; the capture's pixel size
        // is the same coordinate space in practice.
        return (0, 0, Int(image.size.width), Int(image.size.height))
    }

    private func send(x: Double, y: Double, click: Bool) async {
        do {
            try await app.moveCursor(x: x, y: y, click: click)
            pointerError = nil
        } catch {
            pointerError = error.localizedDescription
        }
    }

    // MARK: - Frames

    /// Fetches a frame, waits a second, and repeats until the view goes away.
    private func refreshLoop() async {
        while !Task.isCancelled {
            do {
                let frame = try await app.liveScreenFrame()
                image = frame
                errorMessage = nil
                lastUpdated = Date()
            } catch {
                errorMessage = error.localizedDescription
            }
            triedFirstFrame = true
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}
