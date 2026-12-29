//
//  LiveScreenView.swift
//  PC Commander
//

import Observation
import SwiftUI
import UIKit

/// The zoom and pan of the live screen, kept in one observable object so the
/// UIKit gesture callbacks always see and change the current values.
@MainActor
@Observable
final class LiveViewport {
    var zoom: CGFloat = 1
    var offset: CGSize = .zero
    var viewSize: CGSize = .zero

    /// Where the phone last put the cursor, shown right away until the PC reports it.
    var pendingCursor: CGPoint?
    var pendingCursorAt = Date.distantPast

    var scrollRemainder: CGFloat = 0
    var lastMoveSent = Date.distantPast

    var isZoomed: Bool { zoom > 1.03 }

    func clamp(imageSize: CGSize) {
        guard imageSize.width > 0, imageSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else { return }
        if zoom <= 1.001 {
            zoom = 1
            offset = .zero
            return
        }
        let scale = min(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let scaledWidth = imageSize.width * scale * zoom
        let scaledHeight = imageSize.height * scale * zoom
        let maxX = max(0, (scaledWidth - viewSize.width) / 2)
        let maxY = max(0, (scaledHeight - viewSize.height) / 2)
        offset.width = min(maxX, max(-maxX, offset.width))
        offset.height = min(maxY, max(-maxY, offset.height))
    }
}

/// A live view of the PC's screen that works as a remote control: tap to click,
/// hold for right-click, one-finger drag moves the cursor, two fingers scroll
/// (or pan when zoomed), pinch zooms, and a key strip types into the PC.
struct LiveScreenView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var errorMessage: String?
    @State private var pointerError: String?
    @State private var lastUpdated: Date?
    @State private var triedFirstFrame = false

    @State private var viewport = LiveViewport()
    @State private var keyStripExpanded = false
    @State private var modifiers: Set<String> = []
    @State private var typedText = ""
    @FocusState private var textFocused: Bool

    private let modifierButtons = ["ctrl", "alt", "shift", "win"]
    private let keyRows: [[(key: String, label: String, name: String)]] = [
        [
            ("esc", "Esc", "Escape"),
            ("tab", "Tab", "Tab"),
            ("backspace", "⌫", "Backspace"),
            ("enter", "Enter", "Enter"),
        ],
        [
            ("up", "↑", "Up arrow"),
            ("left", "←", "Left arrow"),
            ("down", "↓", "Down arrow"),
            ("right", "→", "Right arrow"),
        ],
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if let image {
                        GeometryReader { geo in
                            screenContent(image: image, size: geo.size)
                        }
                        .background(Color.black)
                    } else {
                        placeholder
                    }

                    keyDrawer
                    statusBar
                }
            }
            .navigationTitle("Live screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        setKeyStrip(expanded: !keyStripExpanded)
                    } label: {
                        Image(systemName: "keyboard")
                            .foregroundStyle(keyStripExpanded ? Theme.cyan : Theme.dimText)
                    }
                    .accessibilityLabel(keyStripExpanded ? "Collapse the key strip" : "Expand the key strip")
                }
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
                Text(viewport.isZoomed
                     ? "Zoomed · 2-finger drag pans"
                     : "Tap click · hold right-click · 2-finger scroll")
                    .font(.caption)
                    .foregroundStyle(Theme.dimText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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

    // MARK: - Screen surface

    private func screenContent(image: UIImage, size: CGSize) -> some View {
        ZStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
                .scaleEffect(viewport.zoom)
                .offset(x: viewport.offset.width, y: viewport.offset.height)
                .allowsHitTesting(false)

            if let point = cursorViewPoint(for: image, size: size) {
                CursorDot()
                    .position(point)
                    .allowsHitTesting(false)
            }

            RemoteGestureOverlay(
                onTap: { point in tap(at: point, image: image, size: size) },
                onLongPress: { point in rightClick(at: point, image: image, size: size) },
                onTwoFingerTap: { point in rightClick(at: point, image: image, size: size) },
                onDrag: { point in drag(to: point, image: image, size: size) },
                onScroll: { deltaY in scroll(by: deltaY) },
                onPan: { delta in pan(by: delta, image: image) },
                onPinch: { scale, center in pinch(by: scale, at: center, image: image, size: size) },
                onPinchEnded: { viewport.clamp(imageSize: image.size) },
                isZoomed: { viewport.isZoomed }
            )
            .accessibilityLabel("PC screen")
            .accessibilityHint("Tap to click, hold for right-click, drag to move the cursor")
        }
        .onAppear { viewport.viewSize = size }
        .onChange(of: size) { _, newSize in viewport.viewSize = newSize }
    }

    // MARK: - Geometry

    /// Where the image is drawn in view coordinates, including zoom and pan.
    private func imageRect(for image: UIImage, size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0,
              image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        let width = image.size.width * scale * viewport.zoom
        let height = image.size.height * scale * viewport.zoom
        let cx = size.width / 2 + viewport.offset.width
        let cy = size.height / 2 + viewport.offset.height
        return CGRect(x: cx - width / 2, y: cy - height / 2, width: width, height: height)
    }

    /// Maps a point in the view to a pixel on the PC's desktop.
    private func screenPoint(forView location: CGPoint, image: UIImage, size: CGSize) -> CGPoint? {
        let rect = imageRect(for: image, size: size)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let fx = min(1, max(0, (location.x - rect.minX) / rect.width))
        let fy = min(1, max(0, (location.y - rect.minY) / rect.height))
        let frame = captureFrame(for: image)
        return CGPoint(
            x: CGFloat(frame.x) + fx * CGFloat(frame.width),
            y: CGFloat(frame.y) + fy * CGFloat(frame.height)
        )
    }

    /// Where the PC's cursor sits in the view, or nil when it is elsewhere.
    private func cursorViewPoint(for image: UIImage, size: CGSize) -> CGPoint? {
        let cursor: CGPoint
        if let pending = viewport.pendingCursor,
           Date().timeIntervalSince(viewport.pendingCursorAt) < 2.0 {
            cursor = pending
        } else if let reported = app.snapshot?.cursor {
            cursor = CGPoint(x: CGFloat(reported.x), y: CGFloat(reported.y))
        } else {
            return nil
        }
        let frame = captureFrame(for: image)
        guard frame.width > 0, frame.height > 0 else { return nil }
        let fx = (cursor.x - CGFloat(frame.x)) / CGFloat(frame.width)
        let fy = (cursor.y - CGFloat(frame.y)) / CGFloat(frame.height)
        guard fx >= 0, fx <= 1, fy >= 0, fy <= 1 else { return nil }
        let rect = imageRect(for: image, size: size)
        return CGPoint(x: rect.minX + fx * rect.width, y: rect.minY + fy * rect.height)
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

    // MARK: - Pointer input

    private func tap(at point: CGPoint, image: UIImage, size: CGSize) {
        guard let pc = screenPoint(forView: point, image: image, size: size) else { return }
        viewport.pendingCursor = pc
        viewport.pendingCursorAt = Date()
        Task {
            do {
                try await app.moveCursor(x: Double(pc.x), y: Double(pc.y), click: true, button: "left")
                pointerError = nil
            } catch {
                pointerError = error.localizedDescription
            }
        }
    }

    private func rightClick(at point: CGPoint, image: UIImage, size: CGSize) {
        guard let pc = screenPoint(forView: point, image: image, size: size) else { return }
        viewport.pendingCursor = pc
        viewport.pendingCursorAt = Date()
        Task {
            do {
                try await app.moveCursor(x: Double(pc.x), y: Double(pc.y), click: true, button: "right")
                pointerError = nil
            } catch {
                pointerError = error.localizedDescription
            }
        }
    }

    private func drag(to point: CGPoint, image: UIImage, size: CGSize) {
        let now = Date()
        guard now.timeIntervalSince(viewport.lastMoveSent) > 0.05 else { return }
        guard let pc = screenPoint(forView: point, image: image, size: size) else { return }
        viewport.lastMoveSent = now
        viewport.pendingCursor = pc
        viewport.pendingCursorAt = Date()
        Task {
            do {
                try await app.moveCursor(x: Double(pc.x), y: Double(pc.y), click: false)
                pointerError = nil
            } catch {
                pointerError = error.localizedDescription
            }
        }
    }

    /// Two fingers: wheel notches when at 1x; the view pans instead when zoomed.
    private func scroll(by deltaY: CGFloat) {
        guard !viewport.isZoomed else { return }
        viewport.scrollRemainder += deltaY
        let notches = Int(viewport.scrollRemainder / 30)
        guard notches != 0 else { return }
        viewport.scrollRemainder -= CGFloat(notches) * 30
        Task {
            do {
                try await app.scrollCursor(notches: notches)
                pointerError = nil
            } catch {
                pointerError = error.localizedDescription
            }
        }
    }

    private func pan(by delta: CGSize, image: UIImage) {
        guard viewport.isZoomed else { return }
        viewport.offset.width += delta.width
        viewport.offset.height += delta.height
        viewport.clamp(imageSize: image.size)
    }

    /// Pinch: zoom around the pinch point, keeping the content under it still.
    private func pinch(by scale: CGFloat, at point: CGPoint, image: UIImage, size: CGSize) {
        let old = viewport.zoom
        let new = min(4, max(1, old * scale))
        guard new != old, size.width > 0, size.height > 0 else { return }
        let cx = size.width / 2
        let cy = size.height / 2
        let ratio = new / old
        viewport.offset.width = point.x - cx - (point.x - cx - viewport.offset.width) * ratio
        viewport.offset.height = point.y - cy - (point.y - cy - viewport.offset.height) * ratio
        viewport.zoom = new
        viewport.clamp(imageSize: image.size)
    }

    // MARK: - Key strip

    private func setKeyStrip(expanded: Bool) {
        if !expanded {
            textFocused = false
        }
        withAnimation(.snappy(duration: 0.25)) {
            keyStripExpanded = expanded
        }
    }

    /// The bottom drawer for the key strip: always a small grab handle; pull it
    /// up, or tap it, to reveal the keys, and drop it down to give the space back.
    private var keyDrawer: some View {
        VStack(spacing: 0) {
            Button {
                setKeyStrip(expanded: !keyStripExpanded)
            } label: {
                VStack(spacing: 5) {
                    Capsule()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 42, height: 5)
                    HStack(spacing: 5) {
                        Image(systemName: keyStripExpanded ? "chevron.down" : "chevron.up")
                            .font(.caption2.weight(.bold))
                        Text(keyStripExpanded ? "Keys" : "Keys · pull up")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(Theme.dimText)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .padding(.bottom, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        if value.translation.height < -25 {
                            setKeyStrip(expanded: true)
                        } else if value.translation.height > 25 {
                            setKeyStrip(expanded: false)
                        }
                    }
            )
            .accessibilityLabel(keyStripExpanded ? "Collapse the key strip" : "Expand the key strip")

            if keyStripExpanded {
                keyStrip
                    .transition(.opacity)
            }
        }
        .background(Theme.card)
    }

    private var keyStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Type on the PC…", text: $typedText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.3))
                    )
                    .focused($textFocused)
                    .onSubmit { sendTypedText() }
                    .accessibilityLabel("Text to type on the PC")
                Button {
                    sendTypedText()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(typedText.isEmpty ? Theme.dimText : Theme.cyan)
                }
                .buttonStyle(.plain)
                .disabled(typedText.isEmpty)
                .accessibilityLabel("Send text to the PC")
            }

            HStack(spacing: 6) {
                ForEach(modifierButtons, id: \.self) { mod in
                    let active = modifiers.contains(mod)
                    Button {
                        if active { modifiers.remove(mod) } else { modifiers.insert(mod) }
                    } label: {
                        Text(mod.capitalized)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(active ? Theme.cyan.opacity(0.35) : Color.white.opacity(0.08))
                            )
                            .foregroundStyle(active ? Theme.cyan : .white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(mod) modifier")
                }
            }

            ForEach(0..<keyRows.count, id: \.self) { rowIndex in
                HStack(spacing: 6) {
                    ForEach(keyRows[rowIndex], id: \.key) { item in
                        Button {
                            sendKey(item.key)
                        } label: {
                            Text(item.label)
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.white.opacity(0.08))
                                )
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.name)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.card)
    }

    private func sendKey(_ key: String) {
        let ordered = modifierButtons.filter { modifiers.contains($0) }
        Task {
            let ok = await app.pressKey(key, modifiers: ordered)
            if ok {
                modifiers.removeAll()
                pointerError = nil
            } else {
                pointerError = app.keyboardError ?? "Could not send the key."
            }
        }
    }

    private func sendTypedText() {
        let text = typedText
        guard !text.isEmpty else { return }
        Task {
            let ok = await app.typeText(text)
            if ok {
                typedText = ""
                pointerError = nil
            } else {
                pointerError = app.keyboardError ?? "Could not type the text."
            }
        }
    }

    // MARK: - Frames

    /// Streams frames while the view is open: a short gap after each frame, so
    /// a fast capture helper gets several frames a second.
    private func refreshLoop() async {
        while !Task.isCancelled {
            let started = Date()
            do {
                let frame = try await app.liveScreenFrame()
                image = frame
                errorMessage = nil
                lastUpdated = Date()
            } catch {
                errorMessage = error.localizedDescription
            }
            triedFirstFrame = true
            let elapsed = Date().timeIntervalSince(started)
            let pause = max(0.06, 0.20 - elapsed)
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        }
    }
}

/// The dot drawn where the PC's cursor is.
private struct CursorDot: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.9))
            Circle()
                .stroke(Color.black.opacity(0.85), lineWidth: 2)
        }
        .frame(width: 12, height: 12)
        .frame(width: 24, height: 24)
    }
}

/// A UIKit gesture layer for the live screen: one-finger drag moves the cursor,
/// long-press or two-finger tap right-clicks, two-finger drag scrolls or pans,
/// a pinch zooms.
private struct RemoteGestureOverlay: UIViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onLongPress: (CGPoint) -> Void
    let onTwoFingerTap: (CGPoint) -> Void
    let onDrag: (CGPoint) -> Void
    let onScroll: (CGFloat) -> Void
    let onPan: (CGSize) -> Void
    let onPinch: (CGFloat, CGPoint) -> Void
    let onPinchEnded: () -> Void
    let isZoomed: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: RemoteGestureOverlay
        weak var view: UIView?
        private var pinchActive = false

        init(_ parent: RemoteGestureOverlay) {
            self.parent = parent
        }

        func attach(to view: UIView) {
            self.view = view

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            singleTap.numberOfTapsRequired = 1
            singleTap.numberOfTouchesRequired = 1

            let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
            twoFingerTap.numberOfTapsRequired = 1
            twoFingerTap.numberOfTouchesRequired = 2

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPress.minimumPressDuration = 0.45
            longPress.allowableMovement = 12

            let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
            drag.minimumNumberOfTouches = 1
            drag.maximumNumberOfTouches = 1

            let twoPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoPan(_:)))
            twoPan.minimumNumberOfTouches = 2
            twoPan.maximumNumberOfTouches = 2

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))

            singleTap.require(toFail: longPress)

            for recognizer in [singleTap, twoFingerTap, longPress, drag, twoPan, pinch] {
                recognizer.delegate = self
                view.addGestureRecognizer(recognizer)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            let pinchPair = (gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
                || (other is UIPinchGestureRecognizer && gestureRecognizer is UIPanGestureRecognizer)
            return pinchPair
        }

        @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view else { return }
            parent.onTap(recognizer.location(in: view))
        }

        @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
            guard let view else { return }
            parent.onTwoFingerTap(recognizer.location(in: view))
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let view else { return }
            parent.onLongPress(recognizer.location(in: view))
        }

        @objc private func handleDrag(_ recognizer: UIPanGestureRecognizer) {
            guard let view else { return }
            switch recognizer.state {
            case .began, .changed:
                parent.onDrag(recognizer.location(in: view))
            default:
                break
            }
        }

        @objc private func handleTwoPan(_ recognizer: UIPanGestureRecognizer) {
            guard let view, !pinchActive else { return }
            switch recognizer.state {
            case .began, .changed:
                let delta = recognizer.translation(in: view)
                recognizer.setTranslation(.zero, in: view)
                if parent.isZoomed() {
                    parent.onPan(CGSize(width: delta.x, height: delta.y))
                } else {
                    parent.onScroll(delta.y)
                }
            default:
                recognizer.setTranslation(.zero, in: view)
            }
        }

        @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let view else { return }
            switch recognizer.state {
            case .began:
                pinchActive = true
            case .changed:
                parent.onPinch(recognizer.scale, recognizer.location(in: view))
                recognizer.scale = 1
            case .ended, .cancelled, .failed:
                pinchActive = false
                parent.onPinchEnded()
            default:
                break
            }
        }
    }
}
