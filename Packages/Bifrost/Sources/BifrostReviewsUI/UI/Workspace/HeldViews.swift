// A reply or a ticket edit the agent has ready, with everything you can do about it, in the card of
// the conversation it's for or under Huginn's card (docs/behaviour/review-window.md, "A reply
// that's ready" and "A ticket edit").
import BifrostLook
import BifrostReviews
import SwiftUI

struct HeldPart: View {
    let card: ProposalCard
    let page: ReviewPage
    var isStray = false
    private var questions: ReviewQuestions { page.questions }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                head
                if case .ticket(let edit)? = card.ask {
                    text(ProposalTexts.ticketPlace(key: edit.key, field: edit.field), SoftLook.text)
                }
                if isStray {
                    if card.tag != .ticket { text(card.place, SoftLook.second) }
                    // What they want is in what they said, when that's known.
                    if let quote = card.quote {
                        text("\u{201C}\(quote)\u{201D}", SoftLook.second).lineLimit(3)
                    } else {
                        text(card.summary, SoftLook.second)
                    }
                }
                if let line = card.line { text(line, SoftLook.second) }
                if let left = card.leftOut { text(left, Look.needsYou) }
                if let note = card.note {
                    text(note, card.isQuiet ? SoftLook.second : Look.needsYou)
                }
            }
            // Once it's posted it's among what's been said.
            if !isDone { texts }
            if card.phase.isSettled {
                if let says = HeldText.says(card) { text(says, SoftLook.second) }
            } else if card.isQuiet {
                UnusedActions(card: card, page: page)
            } else {
                actions
            }
        }
        .agentBox(isQuiet: card.isQuiet || card.phase.isOver)
    }

    private var head: some View {
        HStack(spacing: 8) {
            icon
            Text(verbatim: HeldText.title(card)).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(SoftLook.strong.color)
            if card.isEdited {
                AuthorTag(author: .edited)
            } else {
                Text(HeldText.written).font(OverviewLook.font(.note))
                    .foregroundStyle(SoftLook.second.color).fixedSize()
            }
            Spacer(minLength: 0)
            CommentLink(card: card)
        }
        .lineLimit(1)
    }

    @ViewBuilder private var texts: some View {
        switch card.ask {
        case .reply(let reply)?:
            LongText(id: card.id, text: questions.posted(reply, card), page: page)
        case .ticket(let edit)?:
            if let texts = edit.texts {
                part(ProposalTexts.ticketFold(edit.field)) {
                    TicketText(id: card.id, texts: texts, page: page)
                }
            }
            part(ProposalTexts.replyFold) {
                LongText(id: card.id, text: questions.posted(edit.reply, card), page: page)
            }
        case .change?, .choices?, .question?, nil: EmptyView()
        }
    }

    private func part(_ title: String, @ViewBuilder _ what: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(OverviewLook.font(.note, .semibold))
                .foregroundStyle(SoftLook.text.color)
            what()
        }
    }

    @ViewBuilder private var icon: some View {
        switch card.phase {
        case .done: StateIcon(state: .passed, size: 14)
        case .applying, .reworking, .working: AgentIcon(icon: .running, size: 14)
        case .outOfDate, .gone, .lost: AgentIcon(icon: .needsYou, size: 14)
        case .ready, .blocked, .noWorkflowScope:
            if card.tag == .reply {
                AgentIcon(icon: .reply, size: 14)
            } else {
                AgentIcon(
                    icon: waits ? .needsYou : card.reading != nil ? .running : .edit, size: 14)
            }
        }
    }

    private func text(_ text: String, _ colour: TokenColour) -> some View {
        AgentBoxText(text: text, colour: colour)
    }

    // MARK: - What you can do

    @ViewBuilder private var actions: some View {
        // The box is only asked to take the focus once it's drawn, so this has to hear of it.
        let _ = questions.focus
        // What you've typed stays when the reply goes out of date, and goes with Redo.
        let hasBox = questions.hasBox(card)
        if hasBox {
            AgentBoxField(card: card, page: page) { questions.tookFocus(card.id) }
        }
        if let why = HeldText.says(card) {
            text(why, isOutOfDate || waits ? Look.needsYou : Look.failed)
        }
        if let reading = card.reading { text(reading, SoftLook.second) }
        if page.links.readsOnly {
            text(AgentText.isOff, SoftLook.second)
        } else if !hasBox, card.canApply {
            text(HeldText.goes(card, asked: questions.asksAgain(card)), SoftLook.second)
        }
        HStack(spacing: 8) {
            if hasBox, card.canAskForChanges, !isOutOfDate {
                button(ProposalTexts.send, isOn: questions.canSend(card), isMain: true) {
                    questions.send(card)
                }
                .help("\(ProposalTexts.send) (\u{2318}\u{21a9})")
            } else {
                if card.canApply {
                    button(HeldText.apply(card), isOn: questions.canApply(card), isMain: true) {
                        questions.apply(card, click: UserClick())
                    }
                }
                if card.actions.contains(.redo) {
                    button(
                        HeldText.redo(card),
                        isOn: questions.can(.redo, card), isMain: true
                    ) { questions.redo(card) }
                }
                if card.canAskForChanges, !isOutOfDate, !card.resolved {
                    button(
                        ProposalTexts.askForChanges, isOn: questions.can(.askForChanges, card)
                    ) { questions.revise(card) }
                }
            }
            if hasBox {
                button(ProposalTexts.cancel, isOn: !card.busy) {
                    questions.cancel(card)
                    page.focusCode()
                }
            }
            button(ProposalTexts.discard, isOn: questions.can(.handleMyself, card)) {
                questions.handleMyself(card)
            }
        }
    }

    // It can't go before you've done something about the ticket or a setting, or looked.
    private var waits: Bool {
        guard card.tag == .ticket, !card.isQuiet, case .blocked = card.phase else { return false }
        return !card.canApply || card.onlyReplies
    }

    private var isDone: Bool {
        if case .done = card.phase { true } else { false }
    }

    private var isOutOfDate: Bool {
        if case .outOfDate = card.phase { true } else { false }
    }

    private func button(
        _ name: String, isOn: Bool, isMain: Bool = false, _ press: @escaping () -> Void
    ) -> some View {
        AgentBoxButton(name: name, isOn: isOn, isMain: isMain, press: press)
    }
}

// The new text of a ticket, with what goes struck through and what comes in marked.
struct TicketText: View {
    let id: CardID
    let texts: TicketTexts
    let page: ReviewPage

    private static let lines = 12

    var body: some View {
        let pieces = page.questions.pieces(texts)
        let short = pieces.map { HeldText.changes(in: $0) }
        let isLong = short != pieces || Prose.isLong(texts.new, lines: Self.lines)
        let isFolded = isLong && page.talkFolds.isFolded(.ticket(id), usually: true)
        VStack(alignment: .leading, spacing: 7) {
            if pieces == nil { AgentBoxText(text: HeldText.tooLongToMark, colour: SoftLook.second) }
            Text(TicketMarks.text(isFolded ? short : pieces, new: texts.new))
                .font(OverviewLook.font(.note))
                .lineHeight(.exact(points: Look.Role.note.line))
                .foregroundStyle(SoftLook.text.color)
                .lineLimit(isFolded ? Self.lines : nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SoftLook.field.color)
            if isLong { ShowAll(part: .ticket(id), isFolded: isFolded, page: page) }
        }
    }
}

private struct ShowAll: View {
    let part: TalkFold
    let isFolded: Bool
    let page: ReviewPage

    var body: some View {
        Button(isFolded ? "Show all" : "Show less") { page.talkFolds.fold(part, !isFolded) }
            .buttonStyle(QuietLink(isUnderlined: true))
    }
}

// Something the agent wrote, as it'll look. A long one is folded until you want to see all of it.
private struct LongText: View {
    let id: CardID
    let text: String
    let page: ReviewPage

    private static let lines = 12

    var body: some View {
        let isLong = Prose.isLong(text, lines: Self.lines)
        let isFolded = isLong && page.talkFolds.isFolded(.held(id), usually: true)
        VStack(alignment: .leading, spacing: 7) {
            Prose(text, lines: isFolded ? Self.lines : nil)
            if isLong { ShowAll(part: .held(id), isFolded: isFolded, page: page) }
        }
    }
}
