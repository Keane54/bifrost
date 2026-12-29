// A row of an Overview (docs/behaviour/overview.md, "A row"): one line with everything in it in a
// wide panel. In a narrow one that's the name and what goes with it, and what waits for the user
// has a second line for what it says. The name takes the room it needs, and the project, the
// context and the time are in columns.
import BifrostLook
import BifrostSessions
import SwiftUI

// How the rows are laid out, in layout units.
package struct OverviewShape: Sendable, Equatable {
    package enum Width: Sendable { case narrow, middle, wide }

    package let width: Width
    package let hasTwoLines: Bool
    // The column of the projects.
    package let project: Double

    // list: how wide the list is. group: what the row is under. project: what the longest one in
    // the list needs. It has that, up to a part of the row.
    package init(list: Double, group: SessionGroup, project: Double = 0) {
        width = list < 560 ? .narrow : list < 700 ? .middle : .wide
        hasTwoLines = width == .narrow && [.attention, .error, .newResponse].contains(group)
        let fixed = Self.left + Self.sign + Self.context + Self.age + Self.right + 5 * 12
        self.project = min(project, max(0, (list - fixed) / 3))
    }

    static let left = 16.0
    static let right = 13.0
    static let line = 18.0
    static let sign = 14.0
    static let eye = 12.0
    static let eyeGap = 4.0
    static let context = 30.0
    static let age = 42.0
    // Between the two lines, so that the buttons on the second stay clear of the context.
    static let betweenLines = 4.0
    // What's beside a short name starts here, so it's in line down the list.
    static let name = 100.0
    var height: Double { hasTwoLines ? 53 : 26 }
    var top: Double { hasTwoLines ? 6 : 3 }
    var buttonsTop: Double { hasTwoLines ? 21 : 0 }
    var gap: Double { width == .narrow ? 8 : 12 }

    // What's at the right of the words. The buttons end where it starts, so they're never over it.
    package func afterWords(_ line: OverviewLine) -> Double {
        if hasTwoLines || line.sign == .pulls { return Self.right }
        let end = Self.right + Self.age + Self.context + 2 * gap
        if width == .narrow { return end + (line.watch == nil ? 0 : Self.eye + gap) }
        return end + (line.project.isEmpty ? 0 : project + gap)
    }
}

// The name with what's beside it. The name takes what it needs and the other has the rest. Only
// when there isn't room for both does the name leave it a part.
package struct NameLayout: Layout {
    let gap: CGFloat
    // Where the other starts at least, unless that would cut it off for nothing.
    var column: CGFloat = 0
    // The part of the room that the other keeps when both are too long.
    let share: Double

    // How wide the name is, in a room without the gap. unbroken: what the other can't go without.
    package func name(
        _ name: CGFloat, beside other: CGFloat, unbroken: CGFloat = 0, room: CGFloat
    ) -> CGFloat {
        if name + other <= room { return max(name, min(column, room - other)) }
        return max(0, min(max(name, column), room - min(other, max(room * share, unbroken))))
    }

    package func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return proposal.replacingUnspecifiedDimensions(
            by: CGSize(
                width: sizes.reduce(gap) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0))
    }

    package func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        guard let first = subviews.first, let other = subviews.last else { return }
        let room = max(0, bounds.width - gap)
        let width = name(
            first.sizeThatFits(.unspecified).width.rounded(.up),
            beside: other.sizeThatFits(.unspecified).width.rounded(.up),
            unbroken: other.sizeThatFits(.zero).width.rounded(.up), room: room)
        first.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: width, height: bounds.height))
        other.place(
            at: CGPoint(x: bounds.minX + width + gap, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: room - width, height: bounds.height))
    }
}

struct OverviewLineView: View {
    let line: OverviewLine
    let shape: OverviewShape
    let style: PanelStyle
    // How wide the buttons are at the end of the words while the pointer is there. The words fade
    // out before them, so nothing in the row moves.
    var buttons: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: style.points(shape.gap)) {
            SignView(line: line, style: style)
            VStack(alignment: .leading, spacing: style.points(OverviewShape.betweenLines)) {
                HStack(spacing: style.points(shape.gap)) {
                    if shape.hasTwoLines {
                        NameLayout(gap: style.points(shape.gap), share: 0.3) {
                            name
                            Text(hasWords ? line.project : "")
                        }
                    } else {
                        NameLayout(
                            gap: style.points(shape.gap), column: style.points(OverviewShape.name),
                            share: 0.4
                        ) {
                            name
                            words(shape.width == .narrow ? line.shortText : line.text)
                        }
                        .mask { besideButtons }
                        if shape.width != .narrow { project }
                    }
                    end
                }
                .frame(height: style.points(OverviewShape.line))
                if shape.hasTwoLines {
                    words(hasWords ? line.shortText : line.project)
                        .frame(height: style.points(OverviewShape.line))
                        .mask { besideButtons }
                }
            }
        }
        .font(style.font(.name))
        .tracking(Look.Role.name.tracking)
        .foregroundStyle(SoftLook.second.color)
        .lineLimit(1)
        .padding(.leading, style.points(OverviewShape.left))
        .padding(.trailing, style.points(OverviewShape.right))
        .padding(.top, style.points(shape.top))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
    }

    // Without any, such as when Live details are off, the project has the second line and the name
    // all of the first.
    private var hasWords: Bool { line.state != nil || !line.shortText.isEmpty }

    @ViewBuilder private var project: some View {
        // The pull requests have none, and their text can use the room.
        if !line.project.isEmpty {
            HStack(spacing: style.points(OverviewShape.eyeGap)) {
                Text(line.project).frame(maxWidth: .infinity, alignment: .leading)
                watched
            }
            .frame(width: style.points(shape.project))
        }
    }

    private var name: some View {
        Text(line.name)
            .font(style.font(.name, weight: line.isLoud ? .semibold : nil))
            .foregroundStyle(nameColour.color)
    }

    private var nameColour: TokenColour {
        switch line.nameTone {
        case .strong: SoftLook.strong
        case .text: SoftLook.text
        // It can be selected, and SoftLook.faint is too dark for that.
        case .faint: SoftLook.second
        }
    }

    private func words(_ text: String) -> some View {
        HStack(spacing: style.points(8)) {
            if let state = line.state {
                Text(state).fixedSize()
                    .foregroundStyle((line.isDismissed ? SoftLook.second : Look.failed).color)
            }
            if !text.isEmpty { Text(text) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var besideButtons: some View {
        HStack(spacing: 0) {
            Color.black
            if buttons > 0 {
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: style.points(28))
                Color.clear.frame(width: buttons)
            }
        }
    }

    @ViewBuilder private var watched: some View {
        if let watch = line.watch {
            ButtonIcon(icon: .eye, size: style.points(OverviewShape.eye))
                .foregroundStyle(watch.token.color)
                .background(TipAnchor(text: "Watched", side: .top))
        }
    }

    @ViewBuilder private var end: some View {
        if shape.width == .narrow { watched }
        if line.sign != .pulls {
            Group {
                if let context = line.context {
                    ContextMark(percent: context, style: style)
                } else {
                    Color.clear
                }
            }
            .frame(width: style.points(OverviewShape.context))
            Text(line.age).monospacedDigit().fixedSize()
                .frame(width: style.points(OverviewShape.age), alignment: .trailing)
        }
    }
}

// How full the context is: the number, and a line under it in the colour of its band.
private struct ContextMark: View {
    let percent: Int
    let style: PanelStyle

    var body: some View {
        Text("\(percent)%")
            .font(style.font(.second))
            .foregroundStyle((percent >= 70 ? SoftLook.strong : SoftLook.second).color)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { space in
                    let share = CGFloat(min(100, max(0, percent))) / 100
                    Color.white.opacity(0.12)
                    band.color.frame(width: space.size.width * share)
                }
                .frame(height: style.points(2))
            }
            .background(TipAnchor(text: FixedTexts.context("\(percent)%"), side: .top))
    }

    private var band: TokenColour {
        switch OverviewFormat.contextBand(Double(percent)) {
        case .low, nil: ThemeTokens.ctxLow
        case .mid: ThemeTokens.ctxMid
        case .high: ThemeTokens.ctxHigh
        }
    }
}

private struct SignView: View {
    let line: OverviewLine
    let style: PanelStyle

    var body: some View {
        Group {
            switch line.sign {
            case .state(let sign):
                ActivitySign(sign: sign, style: style, isDismissed: line.isDismissed)
            case .newResponse:
                Look.new.color.frame(width: style.points(7), height: style.points(7))
            case .pulls: ButtonIcon(icon: .gitPullRequest, size: style.points(14))
            }
        }
        .frame(
            width: style.points(OverviewShape.sign), height: style.points(OverviewShape.line))
    }
}

// MARK: - The buttons

// What the buttons at the end of the words in a row, or at the right of the heading of the new
// responses, do.
@MainActor
struct OverviewRowButtons: View {
    // One with its words.
    struct Words {
        var title: String
        var tip: String?
        var run: () -> Void
    }

    // Dismiss or Mark as read, as an icon.
    struct Mark {
        var action: ActionID
        var tip: String
        var run: () -> Void
    }

    var words: Words?
    var mark: Mark?
    // In the heading the words have no edge, as the heading is a button itself.
    var isInHeading = false
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(3)) {
            if let words {
                button(words)
                    .background { if let tip = words.tip { TipAnchor(text: tip, side: .top) } }
            }
            if let mark {
                Button(action: mark.run) {
                    ButtonIcon(icon: mark.action == .markRead ? .check : .x, size: style.points(14))
                        .frame(width: style.points(24), height: style.points(20))
                }
                .buttonStyle(
                    IconButtonStyle(
                        style: style, colour: SoftLook.second.color,
                        hoverColour: SoftLook.strong.color,
                        hoverFill: SoftLook.raisedMore.color)
                )
                .accessibilityLabel(mark.action.label)
                .background(TipAnchor(text: mark.tip, side: .top))
            }
        }
        .padding(.trailing, style.points(isInHeading ? 9 : 0))
        .frame(maxHeight: .infinity)
        .focusable(false)
        .focusEffectDisabled()
    }

    @ViewBuilder private func button(_ words: Words) -> some View {
        if isInHeading {
            Button(words.title, action: words.run)
                .buttonStyle(
                    IconButtonStyle(
                        style: style, colour: SoftLook.second.color,
                        hoverColour: SoftLook.strong.color, hoverFill: .clear)
                )
                .font(style.font(.name)).tracking(Look.Role.name.tracking).fixedSize()
        } else {
            Button(words.title, action: words.run)
                .buttonStyle(LookButtonStyle(style: style, small: true))
        }
    }
}
