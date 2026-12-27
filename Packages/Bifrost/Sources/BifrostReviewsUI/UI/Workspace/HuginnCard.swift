// The card that says what Huginn needs from you, the same one on Overview and on Feedback
// (docs/behaviour/review-window.md, "Huginn's card"). AgentWork says what's in it, and with nothing
// for you to do there's no card.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct HuginnCard: View {
    let page: ReviewPage
    // Where this one is. The other tab has the same card and stays alive behind the one in front,
    // and the keyboard is only for that one.
    var section = ReviewSection.overview
    // What Feedback scrolls to.
    static let place = "agent"

    var body: some View {
        if let work = page.agentWork, let need = work.needsYou {
            AsksToPush(page: page) { push in
                NeedCard(work: work, need: need, page: page, section: section, push: push)
            }
            // View in Apply all took you to what's in it.
            .marked(page.marked.map { page.place(of: $0) == Self.place } == true)
        }
    }
}

private struct NeedCard: View {
    let work: AgentWork
    let need: AgentWork.Need
    let page: ReviewPage
    let section: ReviewSection
    let push: () -> Void

    private static let icon: CGFloat = 14
    private static let left: CGFloat = 16
    private static let gap: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.frame(minHeight: 52)
            if need.trouble != nil || question != nil || fix != nil || !need.fixes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let trouble = need.trouble { text(trouble) }
                    if let question { CardQuestion(card: question, page: page, section: section) }
                    if !need.fixes.isEmpty { fixes }
                    if let fix { CardFix(fix: fix, page: page, push: push) }
                }
                .padding(.leading, Self.icon + Self.gap)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, Self.left)
        .padding(.trailing, 14)
        .background {
            LinearGradient(
                colors: [Look.agent.opacity(0.18).color, Look.agent.opacity(0.09).color],
                startPoint: .leading, endPoint: .trailing)
        }
        .overlay(alignment: .leading) {
            Look.agent.color.frame(width: 3).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AgentText.huginn)
    }

    // The buttons go under the words before those get too narrow to read.
    private var head: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Self.gap) {
                words.frame(
                    minWidth: 240, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                buttons.padding(.leading, Self.icon + Self.gap)
            }
            .padding(.vertical, 14)
        }
    }

    private var words: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
            AgentIcon(icon: need.icon, size: Self.icon).onTextLine()
            Text(verbatim: need.title).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(SoftLook.strong.color)
                .layoutPriority(1)
            if let line = need.line { text(line) }
        }
        .padding(.vertical, 8)
    }

    private func text(_ text: String) -> some View {
        Text(verbatim: text).font(OverviewLook.font(.name))
            .foregroundStyle(SoftLook.agentText.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    // MARK: - What you can do

    private var buttons: some View {
        HStack(spacing: 8) {
            if case .fix(let id)? = need.inside {
                if fix == nil {
                    Button("View fix") { page.fixes.showInCard(id) }
                        .buttonStyle(CardButtonStyle())
                }
                ForEach(need.buttons.filter { $0 != .fixes }, id: \.self, content: button)
            } else {
                if let elsewhere {
                    Button(AgentText.answer) { page.answer(elsewhere) }
                        .buttonStyle(CardButtonStyle())
                }
                ForEach(need.buttons, id: \.self, content: button)
            }
            // The heading of the review has it when that's on the page.
            if section != .feedback || !page.showsHuginn {
                let menu = HuginnMenu(work: work, need: need, page: page, section: section)
                if !menu.isEmpty {
                    Menu {
                        menu
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 13))
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(CardIconStyle())
                    .help(AgentText.more)
                    .accessibilityLabel(AgentText.more)
                }
            }
            if fix != nil {
                Button {
                    page.fixes.showInCard(nil)
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(CardIconStyle())
                .help("Close")
                .accessibilityLabel("Close fix")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func button(_ action: AgentAction) -> some View {
        let isOff = work.off.contains(action)
        let button = Button(AgentText.card(action, work.naming)) { page.run(action) }
            .disabled(isOff)
            .help(isOff ? work.whyOff ?? "" : "")
        // What it's about can have its button already.
        if action == need.buttons.first, elsewhere == nil, need.fixes.isEmpty {
            button.buttonStyle(CardButtonStyle())
        } else {
            button.buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
        }
    }

    // MARK: - What's open in it

    private var question: ProposalCard? { page.question(need, in: section) }

    // Its conversation is on this page, with the choices, the box and what went wrong.
    private var elsewhere: CardID? {
        guard question == nil, case .question(let id)? = need.inside else { return nil }
        return id
    }

    // Each opens in here by itself.
    private var fixes: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(need.fixes, id: \.id) { fix in
                HStack(spacing: Self.gap) {
                    text(fix.name).lineLimit(1).help(fix.name)
                    if fix.state != FixText.ready {
                        Text(fix.state).font(OverviewLook.font(.note))
                            .foregroundStyle(SoftLook.second.color).fixedSize()
                    }
                    Spacer(minLength: 0)
                    Button("View") { page.fixes.showInCard(fix.id) }
                        .buttonStyle(CardButtonStyle())
                        .accessibilityLabel("View \(fix.name)")
                }
            }
        }
    }

    private var fix: ReadyFix? {
        guard case .fix(let id)? = need.inside, page.fixes.cardID == id else { return nil }
        return page.fixes.all.first { $0.id == id }
    }
}

// What the agent can do now, the same in the card and at the heading in Feedback. What there's
// nothing to do for isn't in it, and what can't start is there with the reason.
struct HuginnMenu: View {
    let work: AgentWork
    // What the card has buttons for already. nil: this is the one at the heading, which has all.
    var need: AgentWork.Need?
    let page: ReviewPage
    var section = ReviewSection.overview

    var body: some View {
        // Whatever the card offers for it, or one you can't answer would never go.
        if let question {
            Section {
                Button("Dismiss question") { page.questions.handleMyself(question) }
            }
        }
        // With one button for all of it, each kind that's ready is here.
        if !ready.isEmpty {
            Section {
                ForEach(ready, id: \.self) { action in
                    Button(AgentText.button(action, work.naming)) { page.run(action) }
                }
            }
        }
        let actions = Self.actions(work, need)
        Section {
            ForEach(actions, id: \.self) { action in
                Button(AgentText.menu(action, work)) { page.run(action) }
                    .disabled(work.off.contains(action))
            }
            if let why = work.whyOff, actions.contains(where: work.off.contains) { Text(why) }
        }
    }

    // The session comes first, as that's always about what's going on now.
    static func actions(_ work: AgentWork, _ need: AgentWork.Need?) -> [AgentAction] {
        let all = work.menu.joined().filter {
            (!work.grey.contains($0) || work.off.contains($0))
                && need?.buttons.contains($0) != true
        }
        let session = AgentAction.item(.openSession)
        return all.filter { $0 == session } + all.filter { $0 != session }
    }

    var isEmpty: Bool {
        question == nil && ready.isEmpty && Self.actions(work, need).isEmpty
    }

    // The one that's in the card here.
    private var question: ProposalCard? {
        page.question(work.needsYou, in: section).flatMap {
            page.questions.can(.handleMyself, $0) ? $0 : nil
        }
    }

    // The fixes aren't here while the card has a button for each.
    private var ready: [AgentAction] {
        let all = work.naming.ready.actions
        if all.count < 2 { return [] }
        return work.needsYou?.fixes.isEmpty == false ? all.filter { $0 != .fixes } : all
    }
}

// MARK: - The fix

// Enough of the one fix to say yes to it: the first lines of the change, what's answered with it,
// and its buttons. Its page has the rest.
private struct CardFix: View {
    let fix: ReadyFix
    let page: ReviewPage
    // Asks before it's pushed.
    let push: () -> Void
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            change
            if let note = fix.card.note { text(note, SoftLook.second) }
            if let left = fix.card.leftOut { text(left, Look.needsYou) }
            reply
            if let checks = fix.card.agentChecks {
                text("\(ProposalTexts.agentChecks): \(checks.text)", SoftLook.second)
                    .help(checks.tip ?? "")
            }
            FixNotes(page: page)
            standing
            actions.padding(.top, 4)
        }
        // Only the first file is read, as that's all of it that shows here.
        .onChange(of: fixes.code.comparisonID, initial: true) {
            if let first = fixes.code.shown.first, first.diff == nil {
                fixes.code.heard(.needs(path: first.path))
            }
        }
    }

    private func text(_ text: String, _ colour: TokenColour) -> some View {
        AgentBoxText(text: text, colour: colour)
    }

    @ViewBuilder private var change: some View {
        if let file = fixes.code.shown.first {
            let lines = file.diff.map { HunkLine.first(of: $0) } ?? []
            let isUnread = fixes.code.unloaded.contains(file.path)
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: FixText.place(file.path, lines, files: fixes.code.shown.count))
                    .foregroundStyle(SoftLook.second.color)
                    .lineLimit(1).truncationMode(.middle)
                if !lines.isEmpty {
                    HunkView(lines: lines)
                        .background(SoftLook.field.color)
                        .overlay {
                            Rectangle().strokeBorder(Look.hairline.color).allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                } else if isUnread {
                    HStack(spacing: 8) {
                        text("Couldn\u{2019}t load changes", SoftLook.second)
                        Button("Try again") { fixes.code.heard(.needs(path: file.path)) }
                            .buttonStyle(WritingLook.button)
                    }
                }
            }
        } else if fixes.problem == nil {
            text("Loading fix\u{2026}", SoftLook.second)
        }
    }

    // What an Apply posts, and the sheet has all of it before it goes.
    @ViewBuilder private var reply: some View {
        let people = fixes.answered(by: fix)
        if !fix.card.isCI {
            VStack(alignment: .leading, spacing: 2) {
                Text(FixText.replies(to: people)).foregroundStyle(SoftLook.second.color)
                Text(FixText.fixedBy).font(OverviewLook.font(.prose))
                    .help(FixText.namesCommit)
            }
        }
    }

    // What stops it, or that it waits in your draft.
    @ViewBuilder private var standing: some View {
        if let problem = fixes.problem {
            HStack(spacing: 8) {
                text(FixText.problem(problem), Look.needsYou)
                if case .notRead = problem {
                    Button("Try again") { fixes.tryAgain() }.buttonStyle(WritingLook.button)
                }
            }
        } else if fixes.isInDraft(fix) {
            text(FixText.isIn(comments: fixes.comments(of: fix)), SoftLook.second)
        } else if let why = fix.card.phase.text {
            text(why, fix.card.phase.isSettled ? SoftLook.second : Look.failed)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            FixActions(fix: fix, page: page, isInCard: true, push: push)
            Button("Open") { page.open(fix: fix.id) }.buttonStyle(WritingLook.button)
                .accessibilityLabel("Open fix")
        }
    }
}

// MARK: - The look

// Huginn's buttons on the card are a little stronger than elsewhere, as the card is tinted too.
struct CardButtonStyle: ButtonStyle {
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
                .font(QueueLook.font(.name, .medium))
                .tracking(QueueLook.tracking)
                .multilineTextAlignment(.leading)
                .foregroundStyle(SoftLook.strong.color)
                .padding(.horizontal, AgentLook.side)
                .padding(.vertical, 3)
                .frame(minHeight: 24)
                .background(Look.agent.opacity(isLit ? 0.32 : 0.18).color)
                .overlay {
                    Rectangle().strokeBorder(Look.agent.opacity(0.55).color)
                        .accessibilityHidden(true)
                }
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// An icon in Huginn's colour, without an edge.
struct CardIconStyle: ButtonStyle {
    @State private var isPointed = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Look.agent.color)
            .frame(width: 26, height: 24)
            .background(isPointed || configuration.isPressed ? Look.hover.color : .clear)
            .contentShape(.rect)
            .onHover { isPointed = $0 }
    }
}
