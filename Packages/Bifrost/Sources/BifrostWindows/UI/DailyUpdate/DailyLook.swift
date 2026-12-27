// The small parts of the Daily update panel in the look of the rebuilt panels
// (docs/behaviour/look.md): its sizes, a link, two choices in one edge, a line with a sign, and a
// row of buttons that goes on to a next line. The colours and the type are roles of Look.
import AppKit
import BifrostLook
import SwiftUI

// In layout units.
enum DailySize {
    static let side = 12.0
    static let gap = 8.0
    static let bar = 32.0
    static let control = 24.0
    static let row = 24.0
    // The least height of the draft with the evidence. A lower panel scrolls as a whole.
    static let leastArea = 160.0
    // Below this width the lengths leave the tabs and go to the buttons at the foot.
    static let narrow = 420.0
    // From this width on the evidence is beside the draft and not under it, and this wide.
    static let sideBySide = 760.0
    static let evidence = 320.0
    // How much of the height the evidence gets under the draft.
    static let evidenceShare = 0.4
    static let off = 0.4
}

extension View {
    // Whole sentences: the system font, and as many lines as they need.
    func note(_ style: PanelStyle, _ colour: TokenColour = Look.text) -> some View {
        font(style.font(.note))
            .foregroundStyle(colour.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// A link, or an action that stays behind the text: the words with the accent under them.
struct DailyLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let isLit = enabled && (hovered || configuration.isPressed)
            configuration.label
                .lineLimit(1)
                .underline(color: (isLit ? Look.accent : Look.accentQuiet).color)
                .foregroundStyle((isLit ? Look.strong : Look.text).color)
                .opacity(enabled ? 1 : DailySize.off)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

// A tab of a work area, or one of two choices: the accent is under the one that's on.
struct DailyTabStyle: ButtonStyle {
    let style: PanelStyle
    let isOn: Bool
    var side = DailySize.side

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, tab: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let tab: DailyTabStyle
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let isLit = tab.isOn || (enabled && hovered)
            configuration.label
                .font(tab.style.font(.name, weight: .medium))
                .lineLimit(1)
                .foregroundStyle((isLit ? Look.strong : Look.second).color)
                .padding(.horizontal, tab.style.points(tab.side))
                .frame(maxHeight: .infinity)
                .background(enabled && configuration.isPressed ? Look.hover.color : .clear)
                .overlay(alignment: .bottom) {
                    if tab.isOn {
                        Rectangle().fill(Look.accent.color)
                            .frame(height: tab.style.points(Look.stripe))
                            .accessibilityHidden(true)
                    }
                }
                .opacity(enabled ? 1 : DailySize.off)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

// What went wrong: only the sign has the colour, and the sentence stays easy to read.
struct DailySignedLine: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .top, spacing: style.points(DailySize.gap)) {
            ButtonIcon(icon: .circleAlert, size: style.points(14))
                .foregroundStyle(Look.failed.color)
                .frame(height: style.points(Look.Role.note.line))
            Text(text).note(style)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// A sign that turns while the drafts are being written. It waits half a second, so a short run
// doesn't flash, and its place is there from the start, so nothing moves.
struct DailySpinner: View {
    let style: PanelStyle
    @State private var shows = false

    var body: some View {
        TurningIcon(turning: shows, icon: ButtonIcon(icon: .loader, size: style.points(12)))
            .foregroundStyle(Look.second.color)
            .opacity(shows ? 1 : 0)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { shows = true }
            }
    }
}

// Views from left to right that go on to a next line when there's no more room.
package struct WrapLayout: Layout {
    private let gap: CGFloat
    // Between two lines, or nil for the same gap.
    private let lineGap: CGFloat?

    package init(gap: CGFloat, lineGap: CGFloat? = nil) {
        self.gap = gap
        self.lineGap = lineGap
    }

    package func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
    ) -> CGSize {
        let lines = lines(proposal.width ?? .infinity, subviews)
        return CGSize(
            width: lines.map(\.width).max() ?? 0,
            height: lines.map(\.height).reduce(0, +)
                + (lineGap ?? gap) * CGFloat(max(lines.count - 1, 0)))
    }

    package func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
    ) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            for (index, size) in line.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                    proposal: ProposedViewSize(size))
                x += size.width + gap
            }
            y += line.height + (lineGap ?? gap)
        }
    }

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        for index in subviews.indices {
            // Nothing is wider than the line, so a long name is cut and stays inside the panel.
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width {
                size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if let last = lines.last, last.width + gap + size.width <= width {
                lines[lines.count - 1].width += gap + size.width
            } else {
                lines.append(Line(width: size.width))
            }
            lines[lines.count - 1].items.append((index, size))
            lines[lines.count - 1].height = max(lines[lines.count - 1].height, size.height)
        }
        return lines
    }
}
