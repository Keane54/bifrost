// The Activity tab of Selected Item (docs/behaviour/actions.md, "The Activity tab"): the agents of
// the session, what it runs in the background, and what happened while the user was away.
import AppKit
import BifrostKeyboard
import BifrostLook
import SwiftUI

struct ActivityTab: View {
    let part: ActivityPart
    let style: PanelStyle
    let focus: AgentsFocusView
    let press: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !part.agents.isEmpty {
                heading("Agents (\(part.agents.count))")
                ForEach(part.agents) { agent in
                    AgentLine(
                        agent: agent, isPicked: focus.state.hasKeys && agent.id == part.picked,
                        style: style
                    ) { press(agent.id) }
                }
            }
            if !part.background.isEmpty {
                heading("Background processes (\(part.background.count))")
                ForEach(Array(part.background.enumerated()), id: \.offset) { _, command in
                    Text(verbatim: command)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, style.points(DetailsSize.side))
                        .padding(.vertical, style.points(4))
                        .background(TipAnchor(text: command, side: .top))
                }
            }
            if !part.events.isEmpty {
                heading("Recent activity (\(part.away))")
                ForEach(part.events) { event in EventLine(event: event, style: style) }
            }
        }
        .padding(.bottom, style.points(16))
        .background(AgentsFocusSlot(view: focus))
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(style.font(.second, weight: .medium))
            .foregroundStyle(SoftLook.faint.color)
            .padding(.horizontal, style.points(DetailsSize.side))
            .padding(.top, style.points(13))
            .padding(.bottom, style.points(4))
            .accessibilityAddTraits(.isHeader)
    }
}

// The task, what the agent's doing under it, and the rest of what's known once the line is open.
private struct AgentLine: View {
    let agent: ActivityPart.Agent
    let isPicked: Bool
    let style: PanelStyle
    let press: () -> Void
    @State private var isPointed = false

    var body: some View {
        HStack(alignment: .top, spacing: style.points(10)) {
            ActivitySign(sign: agent.words.sign, style: style)
                .padding(.top, style.points(2))
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: agent.task)
                    .foregroundStyle(SoftLook.strong.color)
                    .lineLimit(agent.isOpen ? nil : 1)
                line.foregroundStyle(SoftLook.second.color)
                    .lineLimit(agent.isOpen ? nil : 1)
                if agent.isOpen { more }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ButtonIcon(icon: .chevronRight, size: style.points(14))
                .foregroundStyle(SoftLook.second.color)
                .rotationEffect(.degrees(agent.isOpen ? 90 : 0))
                .padding(.top, style.points(2))
                .accessibilityHidden(true)
        }
        // An agent of an agent is one step in, and very deep ones share the last step.
        .padding(.leading, style.points(18 * Double(min(agent.depth, 4))))
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(5))
        .padding(.bottom, style.points(6))
        .background(isPicked ? Look.selected.color : isPointed ? SoftLook.sideBar.color : .clear)
        .overlay(alignment: .leading) {
            if isPicked {
                Look.accent.color.frame(width: style.points(Look.stripe)).accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            Look.rowLine.color.frame(height: 1).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onHover { isPointed = $0 }
        .onTapGesture(perform: press)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(agent.isOpen ? "Open" : "Closed")
        .accessibilityAction(.default, press)
    }

    // The state is in red when the agent failed.
    private var line: Text {
        guard agent.words.tone == .red, agent.line.hasPrefix(agent.words.state) else {
            return Text(verbatim: agent.line)
        }
        let state = Text(verbatim: agent.words.state).foregroundStyle(Look.failed.color)
        let rest = Text(verbatim: String(agent.line.dropFirst(agent.words.state.count)))
        return Text("\(state)\(rest)")
    }

    @ViewBuilder private var more: some View {
        if let result = agent.result {
            Text(verbatim: result)
                .font(style.font(.note)).tracking(0)
                .foregroundStyle(SoftLook.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, style.points(4))
        }
        ForEach(agent.facts) { fact in
            FactLine(fact: fact, style: style).padding(.top, style.points(3))
        }
    }
}

private struct EventLine: View {
    let event: ActivityPart.Event
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.points(10)) {
            Text(event.time)
                .foregroundStyle(SoftLook.faint.color)
                .frame(minWidth: style.points(40), alignment: .leading)
                .fixedSize()
            Text(verbatim: event.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TipAnchor(text: event.text, side: .top))
            Text(event.kind)
                .foregroundStyle((event.isRed ? Look.failed : SoftLook.second).color)
                .fixedSize()
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.vertical, style.points(4))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The keyboard

// Where the keyboard is while it's in the list of agents. It's behind the lines and draws nothing.
// The mark of a control keeps the arrows and Enter here, and the other single keys still act.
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

private struct AgentsFocusSlot: NSViewRepresentable {
    let view: AgentsFocusView

    func makeNSView(context: Context) -> AgentsFocusView { view }
    func updateNSView(_ view: AgentsFocusView, context: Context) {}
}
