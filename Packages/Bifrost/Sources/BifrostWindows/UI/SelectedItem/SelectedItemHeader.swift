// The header of Selected Item (docs/behaviour/actions.md, "The header"): the name with the buttons,
// and under it the state with the context at the right. It never scrolls, except in a panel that's
// too low for anything else.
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
    // From here on Mark as read is there in words.
    private static let words = 480.0
    private static let narrow = 330.0
    private var isNarrow: Bool { width <= style.points(Self.narrow) }

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(3)) {
            HStack(spacing: style.points(8)) {
                Text(verbatim: details.name)
                    .font(style.font(.heading))
                    .foregroundStyle(SoftLook.strong.color)
                    .lineLimit(1)
                    .background(TipAnchor(text: details.nameTip, side: .top))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                HStack(spacing: style.points(8)) {
                    if let next = details.next { button(next, isMain: false) }
                    button(details.main, isMain: true)
                    MoreButton(style: style) { model.more(details.sessionId, from: $0) }
                        .padding(.trailing, style.points(-6))
                }
                .layoutPriority(1)
            }
            .frame(height: style.points(24))
            HStack(spacing: style.points(8)) {
                HStack(spacing: style.points(3)) {
                    StateView(details: details, style: style)
                    if let mark = details.mark {
                        MarkButton(
                            mark: mark, tip: model.markTip(mark),
                            hasWords: width >= style.points(Self.words), style: style
                        ) { model.press(mark, details.sessionId) }
                    }
                }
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
        .onChange(of: details.status?.text) { _, text in Self.say(text) }
    }

    @ViewBuilder
    private func button(_ button: HeaderButton, isMain: Bool) -> some View {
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
            label.buttonStyle(LookButtonStyle(style: style, main: isMain, small: true))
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

// What to do about the state without opening the session: a cross for Dismiss, a tick for Mark as
// read where there's no room for the words, and Restore for what was dismissed.
private struct MarkButton: View {
    let mark: ActionID
    let tip: String
    let hasWords: Bool
    let style: PanelStyle
    let press: @MainActor () -> Void

    var body: some View {
        if mark == .restore || (mark == .markRead && hasWords) {
            Button(mark.label, action: press)
                .buttonStyle(QuietLink())
                .fixedSize()
                .focusable(false)
                .padding(.leading, style.points(5))
                .background(TipAnchor(text: tip, side: .top))
        } else {
            IconButton(
                icon: mark == .markRead ? .check : .x, label: mark.label, tip: tip, style: style,
                action: press)
        }
    }
}

private struct StateView: View {
    let details: SelectedItemDetails
    let style: PanelStyle

    private var state: StateLine { details.state }
    // A new response, which has the same sign and colour as in the Overview.
    private var isNew: Bool { details.mark == .markRead }

    private var colour: Color {
        isNew
            ? Look.new.color
            : details.isDismissed ? SoftLook.second.color : state.words.colour
    }

    var body: some View {
        HStack(spacing: style.points(8)) {
            if isNew {
                Look.new.color.frame(width: style.points(7), height: style.points(7))
                    .frame(width: style.points(DetailsSize.sign))
                    .accessibilityHidden(true)
            } else {
                ActivitySign(
                    sign: state.words.sign, style: style, isDismissed: details.isDismissed)
            }
            HStack(spacing: 0) {
                Text(state.words.state).foregroundStyle(colour).fixedSize()
                if let tool = state.tool {
                    Text(verbatim: ", \(tool)").foregroundStyle(SoftLook.second.color)
                        .lineLimit(1).truncationMode(.tail)
                }
                if let time = state.toolTime {
                    Text(", \(time.text)").fixedSize()
                        .foregroundStyle(
                            (time.style == .amber ? Look.needsYou : SoftLook.second).color)
                }
            }
            if let age = state.age {
                Text(age).foregroundStyle(SoftLook.faint.color).fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension ActivityWords {
    // The colour of the state in Selected Item.
    @MainActor var colour: Color {
        switch tone {
        case .red: Look.failed.color
        case .new: Look.new.color
        case .active: SoftLook.strong.color
        case .dim, .parked: SoftLook.second.color
        }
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
