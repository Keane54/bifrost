// The cards of the Proposals panel (docs/behaviour/reviews.md, "The Proposals panel"): the card of
// the question about failed CI first, then one card for each unanswered question of the PR,
// oldest first. A card's texts come from what the round stored, the board and the gh login's
// scopes. What only the panel knows, such as a running Apply or a patch that won't show, the flow
// adds on top (ProposalsFlow).
import Foundation

// A card: an item's question, or the question about failed CI.
package enum CardID: Hashable, Sendable {
    case item(NodeID)
    case ci

    package var item: NodeID? {
        if case .item(let item) = self { item } else { nil }
    }
}

package enum CardTag: Sendable, Equatable {
    case workflow, code, ticket, choice, reply, question, ci

    package var text: String {
        switch self {
        case .workflow: ProposalTexts.workflowTag
        case .code: ProposalTexts.codeTag
        case .ticket: ProposalTexts.ticketTag
        case .choice: ProposalTexts.choiceTag
        case .reply: ProposalTexts.replyTag
        case .question: ProposalTexts.questionTag
        case .ci: ProposalTexts.ciTag
        }
    }
}

// Where a card is. outOfDate, noWorkflowScope and blocked come from the state, the board and the
// gh login (ProposalCards), and the flow can set them after an Apply too. The flow keeps the
// others, so a card never spins after a quit.
package enum CardPhase: Sendable, Equatable {
    case ready
    // Its Apply runs.
    case applying
    // Its Apply went, with what went. The card stays until the panel closes.
    case done(String)
    // Ask for changes or Redo it went back to the session.
    case reworking
    // A pick or a typed answer went back to the session.
    case working
    // It doesn't apply as it is any more, so it offers Redo it.
    case outOfDate(String)
    // A workflow change that the gh login can't push.
    case noWorkflowScope
    // Why Apply is off, or why the last Apply stopped or didn't go.
    case blocked(String)
    // Its proposal left the state before its Apply could go, so it says so and takes no click.
    // Like a done card, it stays until the panel closes.
    case gone
    // A held CI fix whose commit is gone from the clone. It stays the way a gone card does.
    case lost(LostFix)

    // The line that stands for the card's state, or nil while it's ready.
    package var text: String? {
        switch self {
        case .ready: nil
        case .applying: ProposalTexts.applying
        case .done(let text), .outOfDate(let text), .blocked(let text): text
        case .reworking: ProposalTexts.reworking
        case .working: ProposalTexts.working
        case .noWorkflowScope: ProposalTexts.noWorkflowScope
        case .gone: ProposalTexts.notNow(.changed)
        case .lost(let lost): ProposalTexts.ciFixLost(lost)
        }
    }

    // True once the card's proposal has left the state with no Apply.
    package var isGone: Bool {
        switch self {
        case .gone, .lost: true
        default: false
        }
    }

    // True while the card waits on something that runs, or once it's done or gone: it takes no
    // click.
    package var isSettled: Bool {
        switch self {
        case .applying, .done, .reworking, .working, .gone, .lost: true
        case .ready, .outOfDate, .noWorkflowScope, .blocked: false
        }
    }
}

// A button of a card that does something now.
package enum CardAction: Sendable, Equatable {
    case apply, askForChanges, redo, pick, somethingElse, send, handleMyself
    // Only on the CI card, in place of an answer (CIQuestion.step).
    case tryAgain
    // Only on a quiet card: use the proposal although its conversation is resolved, or drop it.
    case bringBack, clear
}

// What the cards need of the ticket board: its name, or nil with none, why it can't read a ticket
// for now, if it can't, and whether a proposal may edit a field now (TicketBoard.canEdit).
package struct BoardFacts {
    package var name: String?
    package var wait: TicketWait?
    package var canEdit: (TicketField) -> Bool

    package init(
        name: String?, wait: TicketWait? = nil, canEdit: @escaping (TicketField) -> Bool
    ) {
        self.name = name
        self.wait = wait
        self.canEdit = canEdit
    }

    package static var none: BoardFacts { BoardFacts(name: nil) { _ in false } }
}

package struct ProposalCard: Identifiable, Equatable {
    package var id: CardID
    package var tag: CardTag
    // The place line: the file and line or the ticket and field, then the author.
    package var place: String
    package var url: URL?
    // It's about a comment outside a conversation, so there's nothing to resolve.
    package var isComment = false
    // The comment's author as the card names them, Copilot as "Copilot".
    package var author: String?
    // The reviewer's comment, folded away. Only with an author to name the fold by.
    package var quote: String?
    // What the reviewer wants, or the question.
    package var summary: String
    // What's ready or suggested, and why, or why a question card needs you. The CI card has its
    // failed jobs here.
    package var line: String?
    // How the agent's own checks went, only for a change.
    package var agentChecks: RowLabel?
    // Why Apply all leaves the card out, or nil.
    package var leftOut: String?
    // What Apply or a pick does. A question card has none.
    package var after: String?
    // What the card applies or answers. nil for the CI card.
    package var ask: Ask?
    package var phase: CardPhase
    // True when Apply goes from here now.
    package var canApply: Bool
    // True when Ask for changes goes back to the session. A ticket edit that can't be applied
    // from here only offers I'll handle it.
    package var canAskForChanges: Bool
    // True on a ticket edit whose read failed and can be tried again.
    package var canReadAgain = false
    // False while the rounds can't take an answer for the card (ProposalRules.takesAnswer),
    // because an Apply or the running round holds it. Only Apply stays, since that's how a kept
    // Apply of the card goes on. The flow sets it.
    package var takesAnswer = true
    // False while something that runs holds a quiet card (ProposalRules.canClear). The flow sets
    // it.
    package var canClear = true
    // True while a click of the panel on the card is on its way, so it takes no other click. The
    // flow sets it.
    package var busy = false
    // True when the card's thread is resolved. No round takes it, so nothing the card could send
    // back would ever be answered: it only keeps Apply, where that's on, and I'll handle it. The
    // flow sets it.
    package var resolved = false
    // True while the question is quiet (Question.isQuiet): it waits for nobody, so the card only
    // offers Bring back, for a proposal that Apply can still take, and Clear.
    package var isQuiet = false
    // What happened to the conversation on GitHub since the round, or nil.
    package var note: String?
    // What can help after a failure that takes no answer (CIQuestion.step), or nil. Only the CI
    // card has one.
    package var step: NextStep?
    // When the comment's question was asked, which orders the cards. nil for the CI card.
    package var at: Date?

    // The buttons that do something now, in the card's order.
    package var actions: [CardAction] {
        if busy { return [] }
        let all: [CardAction]
        if isQuiet && !phase.isSettled {
            return (canBringBack && takesAnswer ? [.bringBack] : []) + (canClear ? [.clear] : [])
        }
        switch phase {
        case .applying, .done, .reworking, .working, .gone, .lost: return []
        // A held CI fix goes out of date when its head moves or its checks pass, which leaves a
        // round nothing to redo, so it only offers I'll handle it.
        case .outOfDate: all = isCI ? [.handleMyself] : [.redo, .handleMyself]
        case .ready, .noWorkflowScope, .blocked:
            switch tag {
            case .choice: all = [.pick, .somethingElse, .handleMyself]
            case .question, .ci:
                switch step {
                case nil: all = [.send, .handleMyself]
                case .again?, .later?, .afterChange?: all = [.tryAgain, .handleMyself]
                case .onGitHub?, .byHand?: all = [.handleMyself]
                }
            case .workflow, .code, .ticket, .reply:
                all =
                    (canApply ? [.apply] : []) + (canAskForChanges ? [.askForChanges] : [])
                    + (canReadAgain ? [.redo] : []) + [.handleMyself]
            }
        }
        let open = resolved ? all.filter { $0 == .apply || $0 == .handleMyself } : all
        return takesAnswer ? open : open.filter { $0 == .apply }
    }

    // True for a ticket edit that may have been written already, so Apply only sends the reply.
    package var onlyReplies: Bool {
        guard case .ticket(let edit)? = ask else { return false }
        return edit.doubtful
    }

    // Without Apply a brought back card would have nothing to do, since no round takes it.
    private var canBringBack: Bool {
        guard canApply else { return false }
        if case .outOfDate = phase { return false }
        return true
    }

    // The placeholder of the card's text box.
    package var placeholder: String {
        switch tag {
        case .choice: ProposalTexts.choicePlaceholder
        case .question, .ci: ProposalTexts.answerPlaceholder
        case .workflow, .code, .ticket, .reply: ProposalTexts.askPlaceholder
        }
    }

    // The title of the open fold of what's proposed: the diff, the ticket's new text or the
    // reply. A ticket edit's reply goes under replyFold too.
    package var fold: String? {
        switch ask {
        case .change?: ProposalTexts.changeFold
        case .ticket(let edit)?: ProposalTexts.ticketFold(edit.field)
        case .reply?: ProposalTexts.replyFold
        case .question?, .choices?, nil: nil
        }
    }

    // True for the card of the question about failed CI or of a held CI fix, which are about the
    // checks rather than a comment.
    package var isCI: Bool { id == .ci || id == .item(CIHold.item) }

    // True for a held CI fix that nobody needs any more, which waits for nothing.
    package var isUnusedFix: Bool {
        guard id == .item(CIHold.item), case .outOfDate = phase else { return false }
        return true
    }

    // The title of the closed fold of the reviewer's comment.
    package var commentFold: String? {
        guard quote != nil, let author else { return nil }
        return ProposalTexts.commentFold(author)
    }
}

package enum ProposalCards {
    // The CI card first, then each unanswered question, oldest first.
    package static func cards(
        _ prState: PRState, ci: OpenCIQuestion?, board: BoardFacts, lacksWorkflowScope: Bool
    ) -> [ProposalCard] {
        let open = prState.questions.filter { $0.value.answer == nil }
            .sorted { ($0.value.at, $0.key.text) < ($1.value.at, $1.key.text) }
            .map { card($0.key, $0.value, board: board, lacksWorkflowScope: lacksWorkflowScope) }
        return (ci.map { [card(ci: $0)] } ?? []) + open
    }

    // The card of an item's question. A change's Apply also needs its patch to show, which only
    // the flow knows (showing).
    package static func card(
        _ id: NodeID, _ question: Question, board: BoardFacts, lacksWorkflowScope: Bool
    ) -> ProposalCard {
        let author = question.author.map(displayName)
        var place = question.place
        if question.kind == .thread, let author {
            place = ProposalTexts.place(place, author: author)
        }
        var card = ProposalCard(
            id: .item(id), tag: .question, place: place, url: question.url, author: author,
            quote: author == nil ? nil : question.body, summary: question.text, line: nil,
            after: nil, ask: question.ask, phase: .ready, canApply: false,
            canAskForChanges: false, at: question.at)
        card.leftOut = question.mayHold.map { ProposalTexts.leftOut($0, line: question.line) }
        card.isComment = question.kind == .comment
        card.isQuiet = question.isQuiet
        card.note = note(question)
        switch question.ask {
        case .question(let reason):
            // Why it needs you goes under the summary. The session's line never shows here: an
            // unrelated ticket keeps it from its round.
            switch reason {
            case .asked: break
            case .offLimits: card.line = ProposalTexts.offLimits
            case .unrelatedTicket: card.line = ProposalTexts.unrelatedTicket
            }
        case .change(let held):
            // A held CI fix has no thread, so its texts say what Apply does and why it went out
            // of date without one.
            let ci = id == CIHold.item
            card.tag = held.touchesWorkflow ? .workflow : .code
            card.line = ProposalTexts.changesReady(held.stat, question.line)
            card.agentChecks = ProposalTexts.agentChecks(question.checks)
            card.after = ci ? ProposalTexts.afterCIFix : ProposalTexts.afterChange
            card.canAskForChanges = true
            if question.outOfDate {
                card.phase = .outOfDate(ci ? ProposalTexts.ciOutOfDate : ProposalTexts.outOfDate)
            } else {
                // Without the workflow scope the card says what to run, and Apply stays on, since
                // Apply reads the scopes again before it gives up (ProposalApply).
                if held.touchesWorkflow && lacksWorkflowScope { card.phase = .noWorkflowScope }
                card.canApply = true
            }
        case .ticket(let edit):
            ticket(&card, edit, question, author: author, board: board)
        case .reply:
            card.tag = .reply
            card.line = question.line
            card.after = ProposalTexts.afterReply
            card.canAskForChanges = true
            if question.outOfDate {
                card.phase = .outOfDate(ProposalTexts.outOfDate)
            } else {
                card.canApply = true
            }
        case .choices:
            card.tag = .choice
            card.line = question.line
            card.after = ProposalTexts.afterChoice
        }
        // The user sent it back, so what it held isn't theirs to send any more.
        if question.answer != nil { card.canApply = false }
        return card
    }

    // What a quiet, reopened or brought back question says about its conversation. A quiet one the
    // user had answered keeps their words in view, but not the fixed line of Redo it.
    private static func note(_ question: Question) -> String? {
        switch question.thread {
        case nil: nil
        case .reopened?: ProposalTexts.reopened
        case .broughtBack?: ProposalTexts.broughtBack
        case .resolved?:
            if let answer = question.answer {
                answer == ProposalRules.redoAnswer ? nil : ProposalTexts.askedBefore(answer)
            } else if case .ticket(let edit) = question.ask, !edit.doubtful {
                ProposalTexts.ticketNotEdited
            } else {
                nil
            }
        }
    }

    // A ticket edit goes from here only while the board can edit its field, its read didn't fail
    // and the card has both texts to show. Without the board or the field it points at Settings and
    // only offers Discard, and after a failed read it offers Try again as well, unless the
    // text is too long. While the board can't read any ticket, a card with no texts yet says why.
    // One that may have been written already needs no board, since only its reply is left to send.
    private static func ticket(
        _ card: inout ProposalCard, _ edit: TicketEdit, _ question: Question, author: String?,
        board: BoardFacts
    ) {
        card.tag = .ticket
        let place = ProposalTexts.ticketPlace(key: edit.key, field: edit.field)
        card.place = author.map { ProposalTexts.place(place, author: $0) } ?? place
        card.line = question.line.map(ProposalTexts.suggestion)
        if edit.doubtful {
            card.phase = .blocked(ProposalTexts.doubtful(edit.key))
            card.canApply = true
            card.canAskForChanges = true
            return
        }
        let editable = board.name.map { _ in board.canEdit(edit.field) } ?? false
        if let name = board.name, editable {
            // Until the board answers with the field's texts, the card says it's reading them
            // rather than what Apply will do.
            card.after =
                edit.texts == nil && !edit.prepareFailed && !question.outOfDate
                ? ProposalTexts.readingTicket(key: edit.key, board: name)
                : ProposalTexts.afterTicket(key: edit.key, board: name)
        }
        card.canAskForChanges = editable && !edit.prepareFailed
        if question.outOfDate {
            card.phase = .outOfDate(ProposalTexts.ticketOutOfDate(edit.key))
        } else if let name = board.name, editable {
            if edit.prepareFailed {
                card.phase = .blocked(
                    edit.tooLong
                        ? ProposalTexts.tooLong(edit.key)
                        : ProposalTexts.couldntRead(key: edit.key, board: name))
                card.canReadAgain = !edit.tooLong
            } else if edit.texts == nil, let wait = board.wait {
                card.phase = .blocked(ProposalTexts.waiting(wait, key: edit.key))
            } else {
                card.canApply = edit.texts != nil
            }
        } else {
            card.phase = .blocked(ProposalTexts.turnOnTicketEdits)
        }
    }

    // The card of the question about failed CI, which keeps its own question text.
    package static func card(ci: OpenCIQuestion) -> ProposalCard {
        var card = ProposalCard(
            id: .ci, tag: .ci, place: ProposalTexts.ciPlace(ci.question.head), url: nil,
            author: nil, quote: nil, summary: ci.question.text,
            line: ProposalTexts.ciFailed(ci.failedJobs), after: nil, ask: nil, phase: .ready,
            canApply: false, canAskForChanges: false)
        card.step = ci.question.step
        return card
    }

    // A change card with its patch as the flow read it, or nil while it loads. Apply only goes
    // once the patch can show, since the user has to see what goes, but size never stops it: the
    // card shows a large one collapsed (HeldDiff). A patch past git's output limit or one that
    // HeldPatch.files can't read turns it off with the reason, as does one git couldn't hand over
    // just now, which is read again. One that git doesn't have any more (the held commit is gone)
    // sends the card out of date, with a held CI fix's own text. A card that's already out of date
    // stays so, and a missing scope keeps its own reason.
    package static func showing(_ card: ProposalCard, patch: PatchRead?, shows: Bool)
        -> ProposalCard
    {
        guard case .change? = card.ask, card.phase == .ready || card.phase == .noWorkflowScope
        else { return card }
        var card = card
        switch patch {
        case nil:
            card.canApply = false
        case .missing?:
            card.phase = .outOfDate(
                card.isCI ? ProposalTexts.ciOutOfDate : ProposalTexts.outOfDate)
            card.canApply = false
        case .unread?:
            if card.phase == .ready { card.phase = .blocked(ProposalTexts.couldntReadPatch) }
            card.canApply = false
        case .overflow?:
            if card.phase == .ready { card.phase = .blocked(ProposalTexts.tooLargeToRead) }
            card.canApply = false
        case .text?:
            if !shows {
                if card.phase == .ready { card.phase = .blocked(ProposalTexts.cantDisplay) }
                card.canApply = false
            }
        }
        return card
    }

    // The footer line shows only when every card is a proposal: a question card or the CI card
    // means an answer that can start a round that pushes.
    package static func footerShows(_ cards: [ProposalCard]) -> Bool {
        cards.allSatisfy { $0.isQuiet || $0.ask?.isProposal == true }
    }

    // The intro counts the cards that still need the user the way Apply all counts them: the
    // comment cards and a held CI fix, but not the CI card, an unused CI fix, a quiet card, one
    // whose Apply went or one whose proposal has gone. With both kinds it names each, and with no
    // comment card it's nil, so a panel with only CI cards keeps the CI intro.
    package static func intro(_ cards: [ProposalCard]) -> String? {
        let open = cards.filter { card in
            if card.id == .ci || card.isUnusedFix || card.isQuiet { return false }
            switch card.phase {
            case .done, .gone, .lost: return false
            default: return true
            }
        }
        let fixes = open.count(where: \.isCI)
        let comments = open.count - fixes
        guard comments > 0 else { return nil }
        if fixes > 0 { return ProposalTexts.intro(comments: comments, ciFixes: fixes) }
        let ready = open.allSatisfy { $0.ask?.allReady == true }
        return ProposalTexts.intro(comments: comments, allProposals: ready)
    }

    // The name the card gives the comment's author: GitHub's Copilot login reads as "Copilot".
    private static func displayName(_ login: String) -> String {
        login == Authors.copilotLogin ? "Copilot" : login
    }
}
