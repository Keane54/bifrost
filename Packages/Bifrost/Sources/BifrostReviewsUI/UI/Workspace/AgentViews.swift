// The agent's button in the bar and its strip in Overview (docs/behaviour/review-window.md, "The
// agent's work"). Both draw the same AgentWork.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// How the agent's buttons look: in its own colour, or like any other while nothing has happened.
struct AgentButtonStyle: ButtonStyle {
    var isQuiet = false
    var isSmall = false
    var side: CGFloat = AgentLook.side

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, look: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let look: AgentButtonStyle
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPointed = false

        var body: some View {
            let isLit = isEnabled && (isPointed || configuration.isPressed)
            let fill =
                look.isQuiet
                ? (isLit ? Look.raisedMore : Look.raised) : Look.agent.opacity(isLit ? 0.3 : 0.14)
            configuration.label
                .font(QueueLook.font(.name, .medium))
                .tracking(QueueLook.tracking)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle((look.isQuiet && !isLit ? Look.text : Look.strong).color)
                .padding(.horizontal, look.side)
                .frame(height: look.isSmall ? 24 : 26)
                .background(fill.color)
                .overlay {
                    Rectangle()
                        .strokeBorder(
                            (look.isQuiet ? Look.controlEdge : Look.agent.opacity(0.45)).color)
                        .accessibilityHidden(true)
                }
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

@MainActor
enum AgentLook {
    static let side: CGFloat = 10
    static let icon: CGFloat = 14
    static let gap: CGFloat = 7
    static let more: CGFloat = 24

    // How much of the button there's room for.
    enum Size { case words, short, icon }

    static func width(_ work: AgentWork, _ size: Size) -> CGFloat {
        let text =
            switch size {
            case .words: work.label
            case .short: work.short
            case .icon: String?.none
            }
        return side * 2 + icon + (text.map { gap + TextWidth.of($0, isMedium: true) } ?? 0)
            + (work.hasMenu ? more : 0)
    }
}

struct AgentIcon: View {
    let icon: AgentWork.Icon
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch icon {
            case .running: StateIcon(state: .running, size: size)
            case .failed: StateIcon(state: .failed, size: size)
            case .agent: symbol("terminal", Look.agent)
            case .waiting: symbol("clock", Look.second)
            case .needsYou: symbol("exclamationmark.circle.fill", Look.needsYou)
            case .commit: symbol("circle.and.line.horizontal", Look.second)
            case .fix: symbol("wrench.adjustable", Look.agent)
            case .reply: symbol("bubble.left", Look.agent)
            case .edit: symbol("square.and.pencil", Look.agent)
            case .conflict: symbol("arrow.triangle.branch", Look.failed)
            case .merge: symbol("arrow.triangle.merge", Look.asked)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, _ colour: TokenColour) -> some View {
        Image(systemName: name).font(.system(size: size - 2)).foregroundStyle(colour.color)
    }
}

// MARK: - In the bar

struct AgentButton: View {
    let work: AgentWork
    let page: ReviewPage
    let size: AgentLook.Size

    var body: some View {
        HStack(spacing: -1) {
            if work.isMenu, work.hasMenu {
                Menu {
                    AgentMenu(work: work, page: page)
                } label: {
                    label
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(AgentButtonStyle(isQuiet: work.isQuiet))
                .help(tip)
                .accessibilityLabel(work.label)
            } else {
                Button(action: press) { label }
                    .buttonStyle(AgentButtonStyle(isQuiet: work.isQuiet))
                    .disabled(isOff)
                    .help(tip)
                    .accessibilityLabel(work.label)
            }
            if work.hasMenu {
                Menu {
                    AgentMenu(work: work, page: page)
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .frame(width: AgentLook.more - 11)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(AgentButtonStyle(isQuiet: work.isQuiet, side: 6))
                .help(AgentText.more)
                .accessibilityLabel(AgentText.more)
            }
        }
        .fixedSize()
    }

    private var label: some View {
        HStack(spacing: AgentLook.gap) {
            AgentIcon(icon: work.icon, size: AgentLook.icon)
            switch size {
            case .words: Text(work.label)
            case .short: if let short = work.short { Text(short) }
            case .icon: EmptyView()
            }
        }
    }

    private var isOff: Bool { work.buttons.first.map(work.off.contains) ?? false }

    // Why it's off, or else what a shortened one leaves out.
    private var tip: String {
        (isOff ? work.whyOff : nil) ?? (size == .words ? work.title : work.label)
    }

    // With nothing to do about it, Overview says what's going on.
    private func press() {
        if let first = work.buttons.first {
            page.run(first)
        } else {
            page.section = .overview
        }
    }
}

struct AgentMenu: View {
    let work: AgentWork
    let page: ReviewPage

    var body: some View {
        ForEach(work.menu, id: \.self) { group in
            Section {
                ForEach(group, id: \.self) { action in
                    let name = AgentText.menu(action, work)
                    let (isGrey, isOff) = (work.grey.contains(action), work.off.contains(action))
                    Button(isOff && !isGrey && page.links.readsOnly ? AgentText.off(name) : name) {
                        page.run(action)
                    }
                    .disabled(isOff || isGrey)
                }
            }
        }
    }
}

// MARK: - In Overview

// The strip, with what has no card of its own right under it. That stays when the last thing the
// strip was about is done, so you still read how it went.
struct AgentSection: View {
    let work: AgentWork?
    let page: ReviewPage

    var body: some View {
        let strays = page.strays
        if work != nil || !strays.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let work { AgentStrip(work: work, page: page) }
                ForEach(strays) { card in
                    AgentPart(card: card, page: page, isStray: true)
                        .overlay { AgentEdge() }
                        .id(card.id.place)
                }
            }
        }
    }
}

private struct AgentEdge: View {
    var body: some View {
        Rectangle().strokeBorder(Look.agent.opacity(0.27).color).allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct AgentStrip: View {
    let work: AgentWork
    let page: ReviewPage

    var body: some View { strip.overlay { AgentEdge() } }

    private var strip: some View {
        // The buttons go under the words before those get too narrow to read.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                words.frame(
                    minWidth: 260, idealWidth: 260, maxWidth: .infinity, alignment: .leading)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                buttons.padding(.leading, 16 + 11)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(Look.agent.opacity(0.06).color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AgentText.review)
    }

    private var words: some View {
        HStack(alignment: .top, spacing: 11) {
            AgentIcon(icon: work.icon).padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: work.title).font(OverviewLook.font(.name, .semibold))
                    .tracking(Look.Role.name.tracking)
                    .foregroundStyle(Look.strong.color)
                // A question can be long, and all of it is where you answer it. A reason isn't
                // anywhere else.
                if let line = work.line {
                    note(text(line)).lineLimit(isQuestion ? 2 : nil).help(isQuestion ? line : "")
                }
                if let trouble = work.trouble { note(Text(verbatim: trouble)) }
            }
        }
    }

    private func note(_ text: Text) -> some View {
        text.font(OverviewLook.font(.note))
            .lineHeight(.exact(points: Look.Role.note.line))
            .foregroundStyle(Look.second.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var isQuestion: Bool { work.buttons.contains(.item(.answerClaude)) }

    // Only the name of a file is set as code. Anything else is as the agent or GitHub wrote it.
    private func text(_ line: String) -> Text {
        let parts = work.icon == .merge ? line.split(separator: "`", maxSplits: 2) : []
        guard parts.count == 3 else { return Text(verbatim: line) }
        let file = Text(verbatim: String(parts[1])).font(WritingLook.code)
            .foregroundStyle(Look.text.color)
        return Text("\(String(parts[0]))\(file)\(String(parts[2]))")
    }

    private var buttons: some View {
        HStack(spacing: 7) {
            ForEach(work.buttons, id: \.self) { action in
                let button = Button(AgentText.button(action, work.naming)) { page.run(action) }
                    .disabled(work.off.contains(action))
                    .help(work.off.contains(action) ? work.whyOff ?? "" : "")
                if action == work.buttons.first, !(work.isMenu && work.isQuiet) {
                    button.buttonStyle(AgentButtonStyle(isSmall: true))
                } else {
                    button.buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                }
            }
        }
        .fixedSize()
    }
}
