//
//  TouchpadView.swift
//  PC Commander
//

import SwiftUI
import UIKit

/// The touch surface: one finger drags the cursor, tap clicks, two-finger tap
/// right-clicks, two-finger drag scrolls.
struct TouchpadSurface: UIViewRepresentable {
    var onMove: (CGFloat, CGFloat) -> Void
    var onClick: (String) -> Void
    var onScroll: (CGFloat) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let coordinator = context.coordinator

        let singlePan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSinglePan(_:)))
        singlePan.minimumNumberOfTouches = 1
        singlePan.maximumNumberOfTouches = 1

        let twoPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoPan(_:)))
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2

        let singleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTouchesRequired = 1

        let twoTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoTap(_:)))
        twoTap.numberOfTouchesRequired = 2
        // A two-finger tap must not also fire the single-finger left click.
        singleTap.require(toFail: twoTap)

        view.addGestureRecognizer(singlePan)
        view.addGestureRecognizer(twoPan)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(twoTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onMove = onMove
        context.coordinator.onClick = onClick
        context.coordinator.onScroll = onScroll
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onMove: onMove, onClick: onClick, onScroll: onScroll)
    }

    final class Coordinator: NSObject {
        var onMove: (CGFloat, CGFloat) -> Void
        var onClick: (String) -> Void
        var onScroll: (CGFloat) -> Void

        init(onMove: @escaping (CGFloat, CGFloat) -> Void,
             onClick: @escaping (String) -> Void,
             onScroll: @escaping (CGFloat) -> Void) {
            self.onMove = onMove
            self.onClick = onClick
            self.onScroll = onScroll
        }

        @objc func handleSinglePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                gesture.setTranslation(.zero, in: view)
            case .changed, .ended:
                let translation = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)
                onMove(translation.x, translation.y)
            default:
                break
            }
        }

        @objc func handleTwoPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                gesture.setTranslation(.zero, in: view)
            case .changed, .ended:
                let translation = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)
                onScroll(translation.y)
            default:
                break
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { onClick("left") }
        }

        @objc func handleTwoTap(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { onClick("right") }
        }
    }
}

struct TouchpadSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 14) {
                    Text("Drag to move · tap to click · two-finger tap for right click · two-finger drag to scroll")
                        .font(.footnote)
                        .foregroundStyle(Theme.dimText)
                        .multilineTextAlignment(.center)

                    TouchpadSurface(
                        onMove: { dx, dy in
                            app.queueMouseMove(dx: Double(dx), dy: Double(dy))
                        },
                        onClick: { button in
                            app.mouseClick(button)
                        },
                        onScroll: { dy in
                            app.queueScroll(dy: Double(dy))
                        }
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Theme.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(Theme.cardStroke, lineWidth: 1)
                            )
                    )
                    .overlay(
                        VStack(spacing: 6) {
                            Image(systemName: "computermouse")
                                .font(.title2)
                            Text("Touchpad")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Theme.dimText)
                        .allowsHitTesting(false)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    HStack(spacing: 12) {
                        Button {
                            app.mouseClick("left")
                        } label: {
                            Label("Left click", systemImage: "cursorarrow.click")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Capsule().fill(Theme.cyan.opacity(0.16)))
                                .foregroundStyle(Theme.cyan)
                        }
                        .buttonStyle(.plain)

                        Button {
                            app.mouseClick("right")
                        } label: {
                            Label("Right click", systemImage: "cursorarrow.click.2")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Capsule().fill(Theme.blue.opacity(0.16)))
                                .foregroundStyle(Theme.blue)
                        }
                        .buttonStyle(.plain)
                    }

                    if let error = app.mouseError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.red)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Touchpad")
            .navigationBarTitleDisplayMode(.inline)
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
