// What a click on a card of a PR changes in its state (docs/behaviour/reviews.md, "The push and the
// writes"): an answer, a pick, Dismiss and Clear, and Revise or Redo on a
// proposal. ReviewRounds saves the change, queues the round and drops the held refs.
import BifrostFoundation
import Foundation

// The answer of the user to one open question of Claude (ProposalsFlow).
package enum QuestionAnswer: Sendable, Equatable {
    // The text goes into the input of the next round.
    case text(String)
    // The user handles the item: it is handled, and no round starts for it.
    case handleMyself
}

// What Bifrost knows at the time of a click that isn't in the state of the PR.
struct CardClick {
    // The items of the PR's running Apply.
    var applying: Set<NodeID> = []
    // The conversations that are resolved on GitHub.
    var resolved: Set<NodeID> = []
    // A round, an own request or an Apply of the PR runs, so it could be sending a kept Apply.
    var isWriting = false
}

extension PRState {
    // The texts of the answers, trimmed, or nil when one of them can't go now, and then none does.
    // Each answer names an open question, a text has from 1 to Question.maxAnswer characters after
    // the trim, and a text only goes to a card that takes an answer now
    // (ProposalRules.takesAnswer), so a round or an Apply never loses it, and never to one whose
    // thread is resolved, which no round would take.
    func texts(of answers: [NodeID: QuestionAnswer], _ click: CardClick) -> [NodeID: String]? {
        guard !answers.isEmpty else { return nil }
        var texts: [NodeID: String] = [:]
        for (id, answer) in answers {
            // Clear also takes a quiet question that the user had answered.
            guard let question = questions[id],
                question.answer == nil || (question.isQuiet && answer == .handleMyself),
                !question.isQuiet || canClear(id, click)
            else { return nil }
            if case .text(let raw) = answer {
                // A held CI fix only goes back through Revise or Redo (reworkCI).
                guard id != CIHold.item else { return nil }
                let text = raw.trimmed()
                guard !text.isEmpty, text.utf16.count <= Question.maxAnswer,
                    ProposalRules.takesAnswer(id, in: self, applying: click.applying),
                    !click.resolved.contains(id)
                else { return nil }
                texts[id] = text
            }
        }
        return texts
    }

    // Clear waits for whatever could be sending a kept Apply.
    private func canClear(_ item: NodeID, _ click: CardClick) -> Bool {
        if ProposalRules.isKept(item, in: self), click.isWriting { return false }
        return ProposalRules.canClear(item, in: self, applying: click.applying)
    }

    // Take the answers, with their texts. An item that the user handles is handled with the time of
    // the question as its reply time, its sentFrom mark waits for its next question
    // (keptSentFrom), and the held ref of its change goes once no other question holds it. An
    // answered item leaves the held items, so the round finds it as work. The result is the held
    // commits that nobody needs any more, or nil when something took one of the cards since, and
    // then nothing changes.
    mutating func take(
        _ answers: [NodeID: QuestionAnswer], texts: [NodeID: String], _ click: CardClick,
        at time: Date
    ) -> Set<CommitID>? {
        let canTake = answers.keys.allSatisfy {
            if texts[$0] != nil {
                return ProposalRules.takesAnswer($0, in: self, applying: click.applying)
            }
            return questions[$0]?.isQuiet != true
                || ProposalRules.canClear($0, in: self, applying: click.applying)
        }
        guard canTake else { return nil }
        var dropped: Set<CommitID> = []
        for (id, answer) in answers {
            guard let question = questions[id] else { continue }
            // Clear on a quiet card ends its kept Apply for good, so neither Try again nor a
            // start sends it. Another card it was for keeps its proposal.
            if answer == .handleMyself, question.isQuiet, !click.isWriting,
                ProposalRules.isKept(id, in: self)
            {
                dropOutbox(now: time, hold: false)
                lastError = nil
            }
            switch answer {
            case .text:
                questions[id]?.answer = texts[id]
                // The user has seen what happened to the conversation, so this answer counts.
                questions[id]?.thread = nil
            case .handleMyself where id == CIHold.item:
                // The user takes the failed CI of that head over, as Dismiss on the CI
                // card does, so no CI round starts on it. A fix that's out of date by now is
                // only cleared, since its failure is over and a new one there still needs a
                // round. It's no comment, so nothing is handled.
                questions[id] = nil
                if case .change(let held) = question.ask {
                    dropped.insert(held.commit)
                    if !question.outOfDate, ci?.chain.contains(held.base) == true {
                        ci?.userHandles = held.base
                    }
                }
            case .handleMyself:
                keepSentFrom(id, now: time)
                questions[id] = nil
                handled[id] = Handled(at: time, lastReplyAt: question.seenUntil)
                if case .change(let held) = question.ask { dropped.insert(held.commit) }
            }
        }
        held.removeAll { answers.keys.contains($0) }
        pruneSentFrom(now: time)
        dropStaleScopeReason()
        return dropped.subtracting(heldCommits)
    }

    // Your words in the place of a reply of the agent's, before it's posted. shown: the question as
    // you had it in front of you, so another reply never gets them. One that may be on GitHub
    // already keeps its text, as the next Apply looks for it there. False: nothing changed.
    mutating func edit(
        _ item: NodeID, reply: String, shown: Question, applying: Set<NodeID>
    ) -> Bool {
        guard var question = questions[item], question == shown, question.answer == nil,
            !question.isQuiet, question.sentFrom == nil, let old = question.ask.reply,
            !reply.trimmed().isEmpty,
            ProposalRules.takesAnswer(item, in: self, applying: applying)
        else { return false }
        let agents = question.agentReply ?? old
        question.ask.reply = reply.cut(utf16: RequestResult.maxReply)
        question.agentReply = question.ask.reply == agents ? nil : agents
        questions[item] = question
        return true
    }

    // What a click on Revise (notes) or Redo (no notes) does.
    struct Rework: Equatable {
        var answer: String
        // The cards that go back to the session, and the ones that go, as somebody resolved their
        // conversations and no round would take them.
        var items: [NodeID]
        var left: [NodeID]
    }

    // Every card that shares the held change gets the same answer, so none of them can push the
    // change the user just sent back, and each has to take an answer now
    // (ProposalRules.takesAnswer), or none changes. Notes have from 1 to Question.maxAnswer
    // characters after the trim. Redo is only for a proposal that's out of date, and its answer
    // is ProposalRules.redoAnswer. nil: the click changes nothing.
    func rework(_ item: NodeID, notes: String?, _ click: CardClick) -> Rework? {
        guard let question = questions[item], question.ask.isProposal, question.answer == nil,
            !click.resolved.contains(item)
        else { return nil }
        let group = ProposalRules.sharers(of: item, in: self)
        guard canRework(group, click) else { return nil }
        let answer: String
        if let notes {
            answer = notes.trimmed()
            guard !answer.isEmpty, answer.utf16.count <= Question.maxAnswer else { return nil }
        } else {
            guard question.outOfDate else { return nil }
            answer = ProposalRules.redoAnswer
        }
        return Rework(
            answer: answer, items: group.filter { !click.resolved.contains($0) },
            left: group.filter(click.resolved.contains))
    }

    private func canRework(_ group: [NodeID], _ click: CardClick) -> Bool {
        group.allSatisfy {
            questions[$0]?.answer == nil
                && ProposalRules.takesAnswer($0, in: self, applying: click.applying)
        }
    }

    // The click stays in the state (reworkOnly), so a restart keeps the round's shape. The answered
    // card still holds the commit, so the ref stays until the rework round prunes it. Nothing marks
    // a card that went handled, so a later round takes it as new work if its thread reopens, and
    // its sentFrom mark waits for that (keptSentFrom). False when something took a card since, and
    // then nothing changes.
    mutating func take(_ rework: Rework, _ click: CardClick, at time: Date) -> Bool {
        guard canRework(rework.items + rework.left, click) else { return false }
        for id in rework.items {
            questions[id]?.answer = rework.answer
            questions[id]?.outOfDate = false
            questions[id]?.thread = nil
        }
        for id in rework.left {
            keepSentFrom(id, now: time)
            questions[id] = nil
        }
        pruneSentFrom(now: time)
        dropStaleScopeReason()
        reworkOnly = true
        held.removeAll { rework.items.contains($0) }
        return true
    }
}
