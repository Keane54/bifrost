// The agents of a session in Selected Item (docs/behaviour/actions.md, "The agents of a session"):
// the counts with Show or Hide agents, and the list. The counts are the header of a section, so
// they stay at the top while the list scrolls under them.
import AppKit
import BifrostKeyboard
import BifrostLook
import SwiftUI

// The heading with the button, and the counts under them, which wrap in a narrow panel.
struct AgentsHeader: View {
    let section: AgentsSection
    let key: String?
    let style: PanelStyle
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: style.points(12)) {
                SectionTitle(text: "Agents", style: style)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: toggle) {
                    KeyedLabel(
                        text: section.isOpen ? "Hide agents" : "Show agents", key: key,
                        style: style)
                }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .focusable(false)
            }
            AgentsHeader.text(section.counts, separator: "\u{A0}· ")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, style.points(4))
            if section.isOpen {
                Text("Run time")
                    .font(style.font(.second))
                    .foregroundStyle(Look.faint.color)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.vertical, style.points(4))
            }
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        // Lines scroll under it, so it has the colour of the panel at full strength.
        .background(section.isOpen ? ThemeTokens.panel(transparency: 0).color : .clear)
        .overlay(alignment: .bottom) {
            if section.isOpen {
                Look.rowLine.color.frame(height: style.points(1)).accessibilityHidden(true)
            }
        }
    }

    // A line never breaks inside a count.
    static func text(_ counts: [AgentsSection.Count], separator: String) -> Text {
        counts.enumerated().reduce(Text(verbatim: "")) { text, next in
            let count = Text(next.element.text.replacing(" ", with: "\u{A0}"))
            let coloured = next.element.isRed ? count.foregroundStyle(Look.failed.color) : count
            return next.offset == 0 ? coloured : Text("\(text)\(separator)\(coloured)")
        }
    }
}

struct AgentsLines: View {
    let section: AgentsSection
    let style: PanelStyle
    // From 600 wide the state has a column of its own.
    let isWide: Bool
    let hasKeys: Bool
    let pick: (String) -> Void

    var body: some View {
        ForEach(section.lines) { line in
            let isPicked = line.id == section.picked
            AgentLine(line: line, isPicked: isPicked, isWide: isWide, style: style)
                .background(background(isPicked))
                .overlay(alignment: .leading) {
                    if isPicked {
                        (hasKeys ? Look.accent : Look.accentQuiet).color
                            .frame(width: style.points(Look.stripe))
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) {
                    Look.rowLine.color.frame(height: style.points(1)).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onTapGesture { pick(line.id) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { pick(line.id) }
        }
    }

    private func background(_ isPicked: Bool) -> Color {
        guard isPicked else { return .clear }
        return (hasKeys ? Look.selected : Look.selectedQuiet).color
    }
}

private struct AgentLine: View {
    let line: AgentsSection.Line
    let isPicked: Bool
    let isWide: Bool
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .top, spacing: style.points(10)) {
            switch line {
            case .ended(let counts, let isOpen):
                ButtonIcon(
                    icon: isOpen ? .chevronDown : .chevronRight,
                    size: style.points(DetailsSize.sign)
                )
                .foregroundStyle(Look.faint.color)
                .padding(.top, style.points(2))
                AgentsHeader.text(counts, separator: ", ")
                    .foregroundStyle(Look.second.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .agent(_, let agent):
                ActivitySign(sign: agent.words.sign, style: style)
                    .padding(.top, style.points(2))
                VStack(alignment: .leading, spacing: 0) {
                    if isWide { wide(agent) } else { narrow(agent) }
                    if isPicked { more(agent) }
                }
            }
        }
        .padding(.leading, step)
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(3))
        .padding(.bottom, style.points(4))
    }

    // An agent of an agent is one step in, and very deep ones share the last step.
    private var step: CGFloat {
        guard case .agent(_, let agent) = line else { return 0 }
        return style.points(18 * Double(min(agent.depth, 4)))
    }

    private func wide(_ agent: AgentsSection.Agent) -> some View {
        HStack(alignment: .top, spacing: style.points(10)) {
            Text(agent.task).frame(width: style.points(184) - step, alignment: .leading)
            ActivityText(words: agent.words).frame(maxWidth: .infinity, alignment: .leading)
            time(agent).frame(width: style.points(76), alignment: .trailing)
        }
    }

    private func narrow(_ agent: AgentsSection.Agent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: style.points(9)) {
                Text(agent.task).frame(maxWidth: .infinity, alignment: .leading)
                time(agent)
            }
            ActivityText(words: agent.words)
        }
    }

    private func time(_ agent: AgentsSection.Agent) -> some View {
        Text(agent.runTime).monospacedDigit().foregroundStyle(Look.second.color).fixedSize()
    }

    @ViewBuilder
    private func more(_ agent: AgentsSection.Agent) -> some View {
        if let result = agent.result {
            Text(result).font(style.font(.note)).foregroundStyle(Look.second.color)
        }
        ForEach(agent.facts) { fact in
            HStack(alignment: .top, spacing: style.points(10)) {
                Text(fact.label)
                    .foregroundStyle(Look.faint.color)
                    .frame(width: style.points(DetailsSize.label), alignment: .leading)
                Text(fact.value).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, style.points(2))
        }
    }
}

// Where the keyboard is while it's in the list. It's behind the lines and draws nothing. The mark
// of a control keeps the arrows and Enter here, and the other single keys of Bifrost still act.
@MainActor
package final class AgentsFocusView: NSView {
    let state = AgentsFocus()
    var leave: () -> Void = {}
    private let model: SelectedItemModel

    init(model: SelectedItemModel) {
        self.model = model
        super.init(frame: .zero)
        identifier = FocusMark.control
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var acceptsFirstResponder: Bool { true }
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
    override package func isAccessibilityElement() -> Bool { false }

    override package func becomeFirstResponder() -> Bool {
        state.hasKeys = true
        return true
    }

    override package func resignFirstResponder() -> Bool {
        state.hasKeys = false
        return true
    }

    override package func keyDown(with event: NSEvent) {
        guard let key = KeyEvent(event, isComposing: false), key.modifiers.isEmpty else {
            return super.keyDown(with: event)
        }
        switch key.key {
        case .named(.arrowUp): model.stepAgent(by: -1)
        case .named(.arrowDown): model.stepAgent(by: 1)
        case .named(.enter): model.enterAgent()
        case .named(.escape): leave()
        default: super.keyDown(with: event)
        }
    }
}

// True while the list has the keyboard.
@MainActor
@Observable
final class AgentsFocus {
    var hasKeys = false
}

struct AgentsFocusSlot: NSViewRepresentable {
    let view: AgentsFocusView

    func makeNSView(context: Context) -> AgentsFocusView { view }
    func updateNSView(_ view: AgentsFocusView, context: Context) {}
}
