// The small parts that the file list, the bar and the headers of Files share: the mark of a file's
// state, how far you are and words you can press (docs/behaviour/review-window.md, "Files").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// An empty ring, a half filled one, or a filled one with a tick, so it's clear without its colour.
struct ViewedIcon: View {
    let state: FilesText.ViewedState
    var size = 14.0

    var body: some View {
        let unit = size / 16
        let accent = Look.accent.color
        ZStack {
            switch state {
            case .notViewed: ring(unit, SoftLook.second.color)
            case .updated:
                ring(unit, accent)
                HalfDisc().fill(accent).padding(unit * 4.2)
            case .viewed:
                Circle().fill(accent).padding(unit * 1.3)
                Tick().stroke(
                    SoftLook.page.color,
                    style: StrokeStyle(lineWidth: unit * 1.7, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func ring(_ unit: Double, _ colour: Color) -> some View {
        Circle().strokeBorder(colour, lineWidth: unit * 1.4).padding(unit * 1.3)
    }

    private struct HalfDisc: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addArc(
                    center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                path.closeSubpath()
            }
        }
    }

    private struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            let unit = rect.width / 16
            return Path { path in
                path.move(to: CGPoint(x: 5 * unit, y: 8.3 * unit))
                path.addLine(to: CGPoint(x: 7.1 * unit, y: 10.4 * unit))
                path.addLine(to: CGPoint(x: 11.1 * unit, y: 6 * unit))
            }
        }
    }
}

// Words you can press, without an edge.
struct WordButtonStyle: ButtonStyle {
    var colour = SoftLook.second

    func makeBody(configuration: Configuration) -> some View {
        Word(configuration: configuration, colour: colour)
    }

    private struct Word: View {
        let configuration: Configuration
        let colour: TokenColour
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPointedAt = false

        var body: some View {
            let isOn = isEnabled && isPointedAt
            configuration.label
                .foregroundStyle((isOn ? SoftLook.strong : colour).color)
                .contentShape(.rect)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isPointedAt = $0 }
        }
    }
}
