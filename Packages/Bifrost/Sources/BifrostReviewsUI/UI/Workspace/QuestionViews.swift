// A question of the agent's with its answer, in the card of the conversation it's about or under
// the agent's strip (docs/behaviour/review-window.md, "Answering Huginn"). HeldViews has what's
// ready to be posted, in the same box.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// What the agent has for you about a conversation or a comment.
struct AgentPart: View {
    let card: ProposalCard
    let page: ReviewPage
    // Under the strip, where nothing around it says what it's about.
    var isStray = false

    var body: some View {
        Group {
            if card.asks {
                QuestionPart(card: card, page: page, isStray: isStray)
            } else {
                HeldPart(card: card, page: page, isStray: isStray)
            }
        }
        .marked(page.marked == card.id)
        .id(card.id.box)
    }
}

struct QuestionPart: View {
    let card: ProposalCard
    let page: ReviewPage
    var isStray = false
    private var questions: ReviewQuestions { page.questions }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AgentIcon(icon: icon, size: 14)
                    Text(verbatim: isStray ? card.place : AgentText.questions(1))
                        .font(OverviewLook.font(.name, .semibold))
                        .foregroundStyle(Look.strong.color)
                    Spacer(minLength: 0)
                    CommentLink(card: card)
                }
                .lineLimit(1)
                if isStray, let quote = card.quote {
                    text("\u{201C}\(quote)\u{201D}", Look.second).lineLimit(3)
                }
                // As the agent wrote it.
                text(card.summary, Look.text)
                if let line = card.line { text(line, Look.second) }
                if let note = card.note { text(note, Look.second) }
            }
            if card.phase.isSettled {
                if let text = card.phase.text { self.text(text, Look.second) }
            } else if card.isQuiet {
                choices
                UnusedActions(card: card, page: page)
            } else {
                answer
            }
        }
        .agentBox(isQuiet: card.isQuiet)
    }

    private var icon: AgentWork.Icon {
        card.phase.isSettled ? .running : card.isQuiet ? .agent : .needsYou
    }

    private func text(_ text: String, _ colour: TokenColour) -> some View {
        AgentBoxText(text: text, colour: colour)
    }

    // MARK: - The answer

    @ViewBuilder private var answer: some View {
        // A row that's there already can be asked to take the focus, and has to hear of it.
        let _ = questions.focus
        choices
        let hasBox = questions.hasBox(card)
        if hasBox { AgentBoxField(card: card, page: page, tookFocus: tookFocus) }
        if let why = card.phase.text { text(why, Look.failed) }
        if page.links.readsOnly { text(AgentText.isOff, Look.second) }
        HStack(spacing: 8) {
            if hasBox {
                button(ProposalTexts.send, isOn: questions.canSend(card), isMain: true) {
                    questions.send(card)
                }
                .help("\(ProposalTexts.send) (\u{2318}\u{21a9})")
                if card.tag == .choice {
                    button(ProposalTexts.cancel, isOn: !card.busy) {
                        questions.cancel(card)
                        page.focusCode()
                    }
                }
            } else if card.tag == .choice {
                button(
                    ProposalTexts.somethingElse + "\u{2026}",
                    isOn: questions.can(.somethingElse, card)
                ) { questions.somethingElse(card) }
            } else if let step = card.step, ![.onGitHub, .byHand].contains(step) {
                button(
                    ProposalTexts.tryAgain, isOn: questions.can(.tryAgain, card), isFirst: true
                ) {
                    questions.tryAgain(card)
                }
            }
            button(
                ProposalTexts.handleIt, isOn: questions.can(.handleMyself, card),
                isFirst: card.step != nil
            ) {
                questions.handleMyself(card)
            }
        }
    }

    @ViewBuilder private var choices: some View {
        if case .choices(let choices)? = card.ask {
            VStack(spacing: 0) {
                ForEach(choices.indices, id: \.self) { index in
                    HairLine()
                    row(choices[index], index)
                }
                HairLine()
            }
        }
    }

    private func row(_ choice: Choice, _ index: Int) -> some View {
        let pick = { questions.pick(index, card) }
        return Button(action: pick) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: choice.label).font(OverviewLook.font(.name, .semibold))
                        .foregroundStyle(Look.strong.color)
                    if let detail = choice.detail {
                        Text(verbatim: detail).font(OverviewLook.font(.note))
                            .foregroundStyle(Look.second.color)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if choice.suggested {
                    Text(ProposalTexts.suggested).font(OverviewLook.font(.note))
                        .foregroundStyle(Look.agent.color)
                        .fixedSize()
                }
            }
        }
        .buttonStyle(ChoiceStyle())
        .byKey(
            isOn: questions.can(.pick, card), wantsFocus: { index == 0 && wantsFocus },
            tookFocus: tookFocus, press: pick)
    }

    private func button(
        _ name: String, isOn: Bool, isMain: Bool = false, isFirst: Bool = false,
        _ press: @escaping () -> Void
    ) -> some View {
        AgentBoxButton(
            name: name, isOn: isOn, isMain: isMain, wantsFocus: { isFirst && wantsFocus },
            tookFocus: tookFocus, press: press)
    }

    // With a box open that's where you go on.
    private var wantsFocus: Bool { questions.focus == card.id && !questions.hasBox(card) }
    private func tookFocus() { questions.tookFocus(card.id) }
}

// What you can do with one whose conversation was resolved. Something you were typing for it is
// still there, to copy or for when you bring it back.
struct UnusedActions: View {
    let card: ProposalCard
    let page: ReviewPage
    private var questions: ReviewQuestions { page.questions }

    var body: some View {
        if !questions.text(card).isEmpty { AgentBoxField(card: card, page: page) {} }
        if let why = card.phase.text { AgentBoxText(text: why, colour: Look.second) }
        if page.links.readsOnly { AgentBoxText(text: AgentText.isOff, colour: Look.second) }
        HStack(spacing: 8) {
            if card.actions.contains(.bringBack) {
                AgentBoxButton(
                    name: ProposalTexts.bringBack, isOn: questions.can(.bringBack, card)
                ) { questions.bringBack(card) }
            }
            AgentBoxButton(name: ProposalTexts.clear, isOn: questions.can(.clear, card)) {
                questions.clear(card)
            }
        }
    }
}

// MARK: - The box and what's in it

// The comment in the browser, until the card is done with.
struct CommentLink: View {
    let card: ProposalCard

    var body: some View {
        if let url = card.commentLink, !card.phase.isSettled {
            Link(ProposalTexts.viewOnGitHub, destination: url)
                .font(OverviewLook.font(.note)).buttonStyle(QuietLink()).fixedSize()
        }
    }
}

struct AgentBoxText: View {
    let text: String
    let colour: TokenColour

    var body: some View {
        Text(verbatim: text).font(OverviewLook.font(.note))
            .lineHeight(.exact(points: Look.Role.note.line))
            .foregroundStyle(colour.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

// Where you type for the agent. Cmd+Return sends it.
struct AgentBoxField: View {
    let card: ProposalCard
    let page: ReviewPage
    let tookFocus: () -> Void
    private var questions: ReviewQuestions { page.questions }

    var body: some View {
        WritingField(
            text: { questions.text(card) }, wantsFocus: { questions.focus == card.id },
            label: card.placeholder, type: { questions.type(card, $0) },
            finish: { questions.send(card) }, close: { page.focusCode() }, tookFocus: tookFocus
        )
        .background(WritingLook.box)
        .overlay(alignment: .topLeading) {
            if questions.text(card).isEmpty {
                Text(card.placeholder).font(WritingLook.code).foregroundStyle(Look.faint.color)
                    .padding(.horizontal, WritingLook.inset.width)
                    .padding(.vertical, WritingLook.inset.height)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

extension View {
    // The line around what you were taken to, as around the conversation J and K are at.
    func marked(_ isMarked: Bool) -> some View {
        overlay {
            if isMarked {
                Rectangle().strokeBorder(Look.accent.color).allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    // The box of everything that's the agent's in Overview: a question, a finding, its summary.
    // isQuiet: you've dealt with it, so it doesn't ask for your attention any more.
    func agentBox(isQuiet: Bool = false) -> some View {
        padding(.horizontal, 13).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isQuiet ? .clear : Look.agent.opacity(0.06).color)
            .overlay(alignment: .leading) {
                (isQuiet ? Look.controlEdge : Look.agent).color.frame(width: Look.stripe)
                    .accessibilityHidden(true)
            }
    }
}

struct AgentBoxButton: View {
    let name: String
    let isOn: Bool
    var isMain = false
    var wantsFocus: () -> Bool = { false }
    var tookFocus: () -> Void = {}
    let press: () -> Void

    var body: some View {
        Button(name, action: press)
            .buttonStyle(isMain ? WritingLook.mainButton : WritingLook.button)
            .byKey(isOn: isOn, wantsFocus: wantsFocus, tookFocus: tookFocus, press: press)
    }
}

// All of the row is the button.
private struct ChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPointed = false

        var body: some View {
            let isLit = isEnabled && (isPointed || configuration.isPressed)
            configuration.label
                .padding(.horizontal, 10).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isLit ? Look.agent.opacity(0.14).color : .clear)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// MARK: - By keyboard

extension View {
    // Tab goes to this button and Return presses it, whatever the Mac's own setting says about
    // buttons and Tab.
    fileprivate func byKey(
        isOn: Bool, wantsFocus: @escaping () -> Bool = { false },
        tookFocus: @escaping () -> Void = {}, press: @escaping () -> Void
    ) -> some View {
        focusable(false).disabled(!isOn)
            .overlay {
                KeyTarget(
                    isOn: isOn, wantsFocus: wantsFocus, tookFocus: tookFocus, press: press
                )
                .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

private struct KeyTarget: NSViewRepresentable {
    let isOn: Bool
    // Asked for when it's needed, as in WritingField.
    let wantsFocus: () -> Bool
    let tookFocus: () -> Void
    let press: () -> Void

    func makeNSView(context: Context) -> KeyTargetView { KeyTargetView() }

    func updateNSView(_ view: KeyTargetView, context: Context) {
        (view.isOn, view.press) = (isOn, press)
        (view.wantsFocus, view.tookFocus) = (wantsFocus, tookFocus)
        view.takeFocus()
    }
}

final class KeyTargetView: NSView {
    var isOn = false
    var press: () -> Void = {}
    var tookFocus: () -> Void = {}
    var wantsFocus: () -> Bool = { false }
    private var isFocused = false { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { isOn }

    override func becomeFirstResponder() -> Bool {
        isFocused = true
        scrollToVisible(bounds)
        return true
    }

    override func resignFirstResponder() -> Bool {
        isFocused = false
        return true
    }

    override func draw(_ dirty: NSRect) {
        guard isFocused else { return }
        Look.accent.nsColor.setFill()
        bounds.frame(withWidth: 1, using: .sourceOver)
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .carriageReturn?, .enter?: if !event.isARepeat, isOn { press() }
        case .tab?: step(1)
        case .backTab?: step(-1)
        default: super.keyDown(with: event)
        }
    }

    // Esc lets go of it, as Tab only goes round these.
    override func cancelOperation(_ sender: Any?) { window?.makeFirstResponder(nil) }

    // Tab doesn't go from one view in a SwiftUI page to the next by itself.
    private func step(_ step: Int) {
        guard let all = window?.contentView.map(Self.all), let at = all.firstIndex(of: self)
        else { return }
        window?.makeFirstResponder(all[(at + step + all.count) % all.count])
    }

    // The ones you can press now, as you'd read them.
    static func all(in view: NSView) -> [KeyTargetView] {
        var (next, found): ([NSView], [(view: KeyTargetView, at: NSRect)]) = ([view], [])
        while let view = next.popLast() {
            if view.isHidden { continue }
            if let target = view as? KeyTargetView, target.isOn {
                found.append((target, target.convert(target.bounds, to: nil)))
            }
            next += view.subviews
        }
        return found.sorted {
            ($1.at.midY, $0.at.minX) < ($0.at.midY, $1.at.minX)
        }.map(\.view)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeFocus()
    }

    // Only one you can see takes it, and one that's off lets it go.
    func takeFocus() {
        guard wantsFocus(), let window, !isHiddenOrHasHiddenAncestor else { return }
        if isOn, window.firstResponder !== self, !window.makeFirstResponder(self) { return }
        // The page changes on this, and SwiftUI may be in the middle of an update.
        Task { [weak self] in
            guard let self else { return }
            tookFocus()
            if isOn { scrollToVisible(bounds) }
        }
    }
}
