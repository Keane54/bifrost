// The header of Selected Item (docs/behaviour/actions.md, "The header"): the name with Interrupt or
// Hand over and the menu, and under it the state with the context at the right. It never scrolls,
// except in a panel that's too low for anything else.
import BifrostLook
import BifrostSessions
import SwiftUI

struct SelectedItemHeader: View {
    let details: SelectedItemDetails
    let style: PanelStyle
    let width: Double
    let model: SelectedItemModel

    // In layout units. Up to here there's no room for the word, and up to the second not for the
    // bar and the keys either.
    private static let noLabel = 440.0
    private static let narrow = 330.0
    private var isNarrow: Bool { width <= style.points(Self.narrow) }

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(3)) {
            HStack(spacing: style.points(8)) {
                Text(verbatim: details.line.name)
                    .font(style.font(.heading))
                    .foregroundStyle(SoftLook.strong.color)
                    .lineLimit(1)
                    .background(TipAnchor(text: details.nameTip, side: .top))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                HStack(spacing: style.points(8)) {
                    if let next = details.next { button(next) }
                    MoreButton(style: style) { model.more(details.sessionId, from: $0) }
                        .padding(.trailing, style.points(-6))
                }
                .layoutPriority(1)
            }
            .frame(height: style.points(24))
            HStack(spacing: style.points(8)) {
                StateView(details: details, style: style)
                Spacer(minLength: 0)
                if let status = details.status, status.kind != .error {
                    NoticeIcon(text: status.text, style: style)
                }
                if let context = details.context {
                    ContextGauge(
                        context: context, hasLabel: width > style.points(Self.noLabel),
                        hasBar: !isNarrow, style: style
                    )
                    .layoutPriority(1)
                }
            }
            .frame(height: style.points(24))
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(10))
        .padding(.bottom, style.points(9))
        .overlay(alignment: .bottom) { HairLine() }
        .onChange(of: details.status?.text) { _, text in Self.say(text) }
    }

    @ViewBuilder
    private func button(_ button: HeaderButton) -> some View {
        let label = Button {
            model.press(button, details.sessionId)
        } label: {
            KeyedLabel(text: button.title, key: isNarrow ? nil : button.key, style: style)
        }
        .disabled(button.reason != nil)
        .focusable(false)
        .accessibilityHint(button.reason ?? "")
        .background(TipAnchor(text: button.reason ?? "", side: .top))
        if button.action == .handOver {
            label.buttonStyle(HandOverStyle(style: style))
        } else {
            label.buttonStyle(LookButtonStyle(style: style, small: true))
        }
    }

    // A screen reader hears a new error or notice.
    private static func say(_ text: String?) {
        guard let text, let app = NSApp else { return }
        NSAccessibility.post(
            element: app, notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }
}

// The words of a button with its key after them.
struct KeyedLabel: View {
    let text: String
    let key: String?
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(7)) {
            Text(text)
            if let key {
                Text(key).font(style.font(.second)).foregroundStyle(SoftLook.second.color)
                    .accessibilityHidden(true)
            }
        }
    }
}

// The context is nearly full, so this one is in the colour of that.
private struct HandOverStyle: ButtonStyle {
    let style: PanelStyle

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, style: style)
    }

    private struct Face: View {
        let configuration: Configuration
        let style: PanelStyle
        @State private var isPointed = false

        var body: some View {
            let colour = ThemeTokens.ctxMid
            configuration.label
                .font(style.font(.name, weight: .medium))
                .tracking(Look.Role.name.tracking)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(SoftLook.strong.color)
                .padding(.horizontal, style.points(10))
                .frame(height: style.points(24))
                .background(
                    colour.opacity(isPointed || configuration.isPressed ? 0.3 : 0.18).color
                )
                .overlay {
                    Rectangle().strokeBorder(colour.color, lineWidth: style.points(1))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onHover { isPointed = $0 }
        }
    }
}

// The menu of the session, which has everything else you can do with it.
private struct MoreButton: View {
    let style: PanelStyle
    let press: (NSView?) -> Void
    @State private var anchor = AnchorBox()

    var body: some View {
        Button {
            press(anchor.view)
        } label: {
            HStack(spacing: style.points(3)) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle().frame(width: style.points(2), height: style.points(2))
                }
            }
        }
        .buttonStyle(
            IconButtonStyle(
                style: style, colour: SoftLook.second.color, hoverColour: SoftLook.strong.color,
                fills: true)
        )
        .frame(width: style.points(24), height: style.points(24))
        .focusable(false)
        .background(ButtonAnchor(box: anchor))
        .background(TipAnchor(text: "More", side: .top))
        .accessibilityLabel("More")
    }
}

// MARK: - The state

private struct StateView: View {
    let details: SelectedItemDetails
    let style: PanelStyle

    var body: some View {
        let line = details.line
        HStack(spacing: style.points(8)) {
            TileSign(sign: line.sign, isDismissed: line.isDismissed, style: style, turns: true)
            Text(details.state).lineLimit(1).layoutPriority(1)
                .foregroundStyle((line.isDismissed ? SoftLook.second : SoftLook.strong).color)
            if let quiet = details.quiet {
                Text(quiet.text).lineLimit(1)
                    .foregroundStyle(
                        (quiet.style == .amber ? Look.needsYou : SoftLook.second).color)
            } else {
                Text(line.stateAge).foregroundStyle(SoftLook.faint.color).fixedSize()
                    .layoutPriority(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// What an action has just done, for a few seconds. It's an icon, so nothing under it moves.
private struct NoticeIcon: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        ButtonIcon(icon: .info, size: style.points(14))
            .foregroundStyle(SoftLook.second.color)
            .frame(width: style.points(16), height: style.points(16))
            .background(TipAnchor(text: text, side: .top))
            .accessibilityElement()
            .accessibilityLabel(text)
    }
}

// How full the context is. Too narrow for the bar, a line under the percent says it.
private struct ContextGauge: View {
    let context: ContextBar
    let hasLabel: Bool
    let hasBar: Bool
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(8)) {
            if hasLabel { Text("Context").foregroundStyle(SoftLook.second.color).fixedSize() }
            Text(context.text)
                .font(style.font(.name, weight: .medium))
                .foregroundStyle(SoftLook.strong.color)
                .fixedSize()
                .frame(minWidth: style.points(25), alignment: .trailing)
                .overlay(alignment: .bottom) {
                    if !hasBar { bar.frame(height: style.points(2)).offset(y: style.points(3)) }
                }
            if hasBar { bar.frame(width: style.points(52), height: style.points(4)) }
        }
        .background(TipAnchor(text: "Context \(context.text)", side: .top))
        .accessibilityElement()
        .accessibilityLabel("Context \(context.text)")
    }

    private var bar: some View {
        GeometryReader { room in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.14)
                context.colour.color.frame(width: room.size.width * context.fill / 100)
            }
        }
    }
}
