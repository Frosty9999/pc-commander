//
//  Theme.swift
//  PC Commander
//

import SwiftUI

enum Theme {
    static let background = Color(red: 0.039, green: 0.055, blue: 0.090)
    static let card = Color(red: 0.075, green: 0.102, blue: 0.157)
    static let cardStroke = Color.white.opacity(0.07)
    static let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    static let blue = Color(red: 0.23, green: 0.51, blue: 0.96)
    static let green = Color(red: 0.20, green: 0.85, blue: 0.55)
    static let amber = Color(red: 0.98, green: 0.66, blue: 0.20)
    static let red = Color(red: 0.95, green: 0.36, blue: 0.36)
    static let dimText = Color.white.opacity(0.55)
}

struct Card<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Theme.cardStroke, lineWidth: 1)
                    )
            )
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1.2)
            .foregroundStyle(Theme.dimText)
    }
}

/// Simple flat sparkline for the CPU/memory history.
struct Sparkline: View {
    let values: [Double]
    var color: Color = Theme.cyan
    var maxValue: Double = 100

    var body: some View {
        GeometryReader { geo in
            let pts = points(width: geo.size.width, height: geo.size.height)
            if pts.count > 1 {
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        for pt in pts { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(color.opacity(0.16))

                    Path { p in
                        p.move(to: pts[0])
                        for pt in pts.dropFirst() { p.addLine(to: pt) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func points(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let maxV = max(maxValue, 1)
        let step = width / CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            let clamped = min(max(value, 0), maxV)
            return CGPoint(
                x: CGFloat(index) * step,
                y: height - CGFloat(clamped / maxV) * height
            )
        }
    }
}
