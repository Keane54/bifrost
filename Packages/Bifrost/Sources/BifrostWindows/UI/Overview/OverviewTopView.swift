// The lines above the rows of an Overview (docs/behaviour/overview.md, "Above the table"). Each
// line is SwiftUI in a host of its own, so a change draws only the lines it's about, and the
// height of the whole is known before the next draw: the table under it never jumps twice.
import AppKit
import BifrostLook
import BifrostSessions
import SwiftUI

// What a click in a line does.
@MainActor
package struct OverviewTopActions {
    package var select: (OverviewSpot) -> Void
    package var open: (OverviewSpot) -> Void
    package var toggle: (String) -> Void
    package var dismissAll: () -> Void

    package init(
        select: @escaping (OverviewSpot) -> Void, open: @escaping (OverviewSpot) -> Void,
        toggle: @escaping (String) -> Void, dismissAll: @escaping () -> Void
    ) {
        self.select = select
        self.open = open
        self.toggle = toggle
        self.dismissAll = dismissAll
    }
}

@MainActor
package final class OverviewTopView: NSView {
    // A line with its height at the width it was measured at.
    private struct Line {
        var item: OverviewTopItem
        var host: PassiveHostingView<OverviewTopLine>
        var height: CGFloat
    }

    private let actions: OverviewTopActions
    private var lines: [OverviewTopItem.Key: Line] = [:]
    package private(set) var items: [OverviewTopItem] = []
    private var width: CGFloat = 0
    private var metrics = CanvasMetrics(interfaceScale: 100)
    #if DEBUG
    // How many lines were drawn anew, for the tests.
    package private(set) var made = 0
    #endif

    package init(actions: OverviewTopActions) {
        self.actions = actions
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    // Show the lines at the width. The result is their height.
    package func show(
        _ items: [OverviewTopItem], width: CGFloat, metrics: CanvasMetrics
    ) -> CGFloat {
        guard items != self.items || width != self.width || metrics != self.metrics else {
            return frame.height
        }
        let resized = width != self.width || metrics != self.metrics
        self.items = items
        self.width = width
        self.metrics = metrics
        let keys = Set(items.map(\.key))
        for (key, line) in lines where !keys.contains(key) {
            line.host.removeFromSuperview()
            lines[key] = nil
        }
        var top: CGFloat = 0
        for item in items {
            let line = line(for: item, resized: resized)
            let place = NSRect(x: 0, y: top, width: width, height: line.height)
            if line.host.frame != place { line.host.frame = place }
            top += line.height
        }
        return top
    }

    private func line(for item: OverviewTopItem, resized: Bool) -> Line {
        let old = lines[item.key]
        if let old, old.item == item, !resized { return old }
        #if DEBUG
        made += 1
        #endif
        let view = OverviewTopLine(
            item: item, width: width, style: PanelStyle(metrics: metrics, transparency: 0),
            actions: actions)
        let host: PassiveHostingView<OverviewTopLine>
        if let old {
            host = old.host
            host.rootView = view
        } else {
            host = PassiveHostingView(rootView: view)
            host.sizingOptions = [.intrinsicContentSize]
            addSubview(host)
        }
        let line = Line(item: item, host: host, height: host.fittingSize.height.rounded(.up))
        lines[item.key] = line
        return line
    }

    // Where the line is, or nil when it isn't there.
    package func place(of spot: OverviewSpot) -> NSRect? {
        items.contains { $0.key == .spot(spot) } ? lines[.spot(spot)]?.host.frame : nil
    }
}

package struct OverviewTopLine: View {
    let item: OverviewTopItem
    let width: CGFloat
    let style: PanelStyle
    let actions: OverviewTopActions

    package var body: some View {
        Group {
            switch item {
            case .heading(let heading):
                if let spot = heading.spot {
                    HeadingLine(heading: heading, style: style)
                        .modifier(clicks(spot, heading.isSelected))
                        .overlay(alignment: .trailing) {
                            QuietButton(
                                title: "Dismiss all", style: style, action: actions.dismissAll)
                        }
                } else {
                    HeadingLine(heading: heading, style: style)
                }
            case .ask(let ask):
                let spot = ask.ask.spot
                AskLine(ask: ask, style: style) {
                    actions.select(spot)
                    actions.open(spot)
                }
                .modifier(clicks(spot, ask.isSelected))
            case .pulls(let text, let isSelected):
                Row(
                    style: style, isNarrow: isNarrow, name: "Pull requests", end: "Reviews",
                    isSelected: isSelected
                ) {
                    ButtonIcon(icon: .gitPullRequest, size: style.points(14))
                        .foregroundStyle(Look.second.color)
                } text: {
                    Text(text).foregroundStyle(Look.text.color)
                }
                .modifier(clicks(.pulls, isSelected))
            case .recent(let recent):
                RecentLines(
                    recent: recent, style: style, isNarrow: isNarrow,
                    clicks: clicks(.recentSession(recent.id), recent.isSelected))
            case .note(let text):
                Text(text).font(style.font(.note)).foregroundStyle(Look.second.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, style.points(38)).padding(.trailing, style.points(12))
                    .padding(.vertical, style.points(6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: width)
    }

    private func clicks(_ spot: OverviewSpot, _ isSelected: Bool) -> Clicks {
        Clicks(spot: spot, isSelected: isSelected, actions: actions)
    }

    private var isNarrow: Bool { width < style.points(600) }
}

// A click selects the line, and opens or closes the events of one about a session. A double-click
// opens what it's about.
private struct Clicks: ViewModifier {
    let spot: OverviewSpot
    let isSelected: Bool
    let actions: OverviewTopActions

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                actions.select(spot)
                if case .recentSession(let id) = spot { actions.toggle(id) }
            }
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    if case .recentSession = spot { return }
                    actions.open(spot)
                }
            )
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// The fill and the stripe of the selected line, and the hover of the others.
private struct LineGround: ViewModifier {
    let isSelected: Bool
    let style: PanelStyle
    var line = Look.rowLine
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(isSelected ? Look.selected.color : hovered ? Look.hover.color : .clear)
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle().fill(Look.accent.color).frame(width: style.points(Look.stripe))
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(line.color).frame(height: style.points(1))
            }
            .onHover { hovered = $0 }
    }
}

private struct HeadingLine: View {
    let heading: OverviewTopItem.Heading
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(8)) {
            Text(heading.title).font(style.font(.name, weight: .semibold))
                .foregroundStyle(Look.strong.color)
            Text(heading.detail).font(style.font(.name)).foregroundStyle(Look.second.color)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.leading, style.points(14)).padding(.trailing, style.points(12))
        .frame(height: style.points(29))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .modifier(LineGround(isSelected: heading.isSelected, style: style, line: Look.hairline))
        .background(Look.band.color)
    }
}

// A button of only its words, which get brighter under the pointer as those of Details do. It
// stands over the line, so a click on it doesn't select the line.
private struct QuietButton: View {
    let title: String
    let style: PanelStyle
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(style.font(.name, weight: .medium)).fixedSize()
                .padding(.horizontal, style.points(12)).frame(maxHeight: .infinity)
        }
        .buttonStyle(PressTintStyle())
        .foregroundStyle((hovered ? Look.strong : Look.second).color)
        .onHover { hovered = $0 }
        .focusable(false)
    }
}

private struct AskLine: View {
    let ask: OverviewTopItem.Ask
    let style: PanelStyle
    let open: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: style.points(10)) {
            ActivitySign(sign: .asks, style: style).padding(.top, style.points(2))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
                    Text(ask.ask.name).font(style.font(.name, weight: .semibold))
                        .foregroundStyle(Look.strong.color).layoutPriority(1)
                    Text([ask.ask.project, ask.ask.agent ?? ""].filter { !$0.isEmpty }
                        .joined(separator: " \u{00b7} "))
                    Spacer(minLength: 0)
                    Text(ask.age).fixedSize()
                }
                .font(style.font(.name)).lineLimit(1).foregroundStyle(Look.second.color)
                .frame(height: style.points(18))
                request
                if ask.isFull, ask.ask.canOpen {
                    OpenSessionButton(title: ask.ask.button, style: style, action: open)
                        .padding(.top, style.points(8))
                }
            }
        }
        .padding(.leading, style.points(14)).padding(.trailing, style.points(12))
        .padding(.top, style.points(8)).padding(.bottom, style.points(10))
        .modifier(LineGround(isSelected: ask.isSelected, style: style))
    }

    @ViewBuilder private var request: some View {
        switch ask.ask.body {
        case .questions(let questions):
            ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
                prose(question.text)
                if ask.isFull, !question.choices.isEmpty {
                    Text(question.choices.joined(separator: "  \u{00b7}  "))
                        .font(style.font(.note)).foregroundStyle(Look.second.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, style.points(3))
                }
            }
        case .call(let label, let text):
            Text(label).font(style.font(.name)).foregroundStyle(Look.second.color)
                .frame(height: style.points(18))
            Text(text).font(style.font(.name)).foregroundStyle(Look.strong.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(8)).padding(.vertical, style.points(5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Look.field.color)
                .overlay {
                    Rectangle().strokeBorder(Look.hairline.color, lineWidth: style.points(1))
                }
                .padding(.top, style.points(4))
        case nil: EmptyView()
        }
    }

    private func prose(_ text: String) -> some View {
        Text(text).font(style.font(.prose)).foregroundStyle(Look.strong.color)
            .lineSpacing(style.points(3))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, style.points(4))
    }
}

// A line of the width of the panel: a sign, a name, a text and what stands at the end. In a narrow
// panel the text goes under the name.
private struct Row<Sign: View, Words: View>: View {
    let style: PanelStyle
    let isNarrow: Bool
    let name: String
    let end: String
    let isSelected: Bool
    @ViewBuilder let sign: Sign
    @ViewBuilder let text: Words

    var body: some View {
        HStack(alignment: .top, spacing: style.points(10)) {
            sign.padding(.top, style.points(2))
            if isNarrow {
                VStack(alignment: .leading, spacing: style.points(2)) {
                    title
                    words
                }
            } else {
                title.frame(width: style.points(190), alignment: .leading)
                words
            }
            Text(end).foregroundStyle(Look.second.color).fixedSize()
                .frame(height: style.points(18))
        }
        .font(style.font(.name))
        .padding(.leading, style.points(14)).padding(.trailing, style.points(12))
        .padding(.top, style.points(5)).padding(.bottom, style.points(6))
        .modifier(LineGround(isSelected: isSelected, style: style))
    }

    private var title: some View {
        Text(name).foregroundStyle(Look.strong.color).lineLimit(1)
            .frame(height: style.points(18))
    }

    private var words: some View {
        text.fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: style.points(18))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecentLines: View {
    let recent: OverviewTopItem.Recent
    let style: PanelStyle
    let isNarrow: Bool
    let clicks: Clicks

    var body: some View {
        VStack(spacing: 0) {
            Row(
                style: style, isNarrow: isNarrow, name: recent.name, end: recent.count,
                isSelected: recent.isSelected
            ) {
                ActivitySign(
                    sign: recent.parts.first?.isBad == true ? .error : .finished, style: style)
            } text: {
                recent.parts.enumerated().reduce(Text("")) { all, part in
                    let dot = part.offset == 0 ? "" : " \u{00b7} "
                    return Text("\(all)\(Text(dot))\(text(part.element, Look.text))")
                }
            }
            .modifier(clicks)
            .accessibilityValue(recent.lines == nil ? "Closed" : "Open")
            // The times of another day have the day too.
            let narrow: CGFloat = recent.lines?.contains { $0.time.count > 5 } == true ? 72 : 44
            ForEach(recent.lines ?? []) { line in
                HStack(alignment: .top, spacing: style.points(10)) {
                    Text(line.time).foregroundStyle(Look.second.color)
                        .frame(width: style.points(isNarrow ? narrow : 190), alignment: .leading)
                    // The text a session wrote can be long, and the state after it always shows.
                    HStack(spacing: style.points(8)) {
                        if let text = line.text {
                            Text(text).foregroundStyle(Look.text.color)
                        }
                        text(line.state, Look.second).layoutPriority(1)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(style.font(.name))
                .padding(.leading, style.points(38)).padding(.trailing, style.points(12))
                .frame(height: style.points(25))
                .modifier(LineGround(isSelected: false, style: style))
            }
        }
    }

    private func text(_ part: OverviewTopItem.Recent.Part, _ colour: TokenColour) -> Text {
        Text(part.text).foregroundStyle((part.isBad ? Look.failed : colour).color)
    }
}
