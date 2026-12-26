// What the end of a CI round changes in the state of its PR, in one save each, so a quit finds the
// round as it was or as it ended and nothing in between.
import BifrostFoundation
import Foundation

// How a CI round ended, with what the state needs to know of it.
enum CIRoundEnd {
    // The commit of the fix on the branch.
    case pushed(CommitID)
    case retried
    // The agent asks the user.
    case asked(String)
    // The save that kept the fix ended the round already (keepCIFix).
    case kept
    // No session ran, so Bifrost asks its own question once for this failure.
    case noTurn(CIMark, key: [JobID], text: String)
    // The agent didn't try the failure, so the key that the round replaced comes back. begun: the
    // fix of a round that was posting when Bifrost quit. unsentRerun: the head of a re-run that
    // was saved and never sent.
    case quiet(CISavedKey?, begun: CommitID? = nil, unsentRerun: CommitID? = nil)
    // The same, for the work of a person in the copy.
    case forYou(CISavedKey?, WaitsForYou)
    // mayBeThere: a fix that GitHub may have. unread: a finished fix that git couldn't read, which
    // the question keeps.
    case failed(CIStop, mayBeThere: CommitID?, unread: CommitID?)
    // git still can't read the fix that this question keeps.
    case stillUnread(CIQuestion?)
}

extension PRState {
    // The end of a CI round: the round goes, and the question that kept its fix, and the mark of
    // the head gets the result.
    mutating func endCIRound(_ end: CIRoundEnd, head: CommitID?, jobs: [String], at time: Date) {
        if let round, round.kind == .ci {
            if let fix = round.fixSHA, ci?.question?.fix == fix { ci?.question = nil }
            self.round = nil
        }
        switch end {
        case .kept: break
        case .pushed(let commit):
            // The fix counts in the budget of the head it was made for. The round proved the copy
            // clean, so an old reason to wait goes.
            waiting = nil
            guard let head else { return }
            var mark = CIRule.chainMark(ci, head: head)
            mark.join(commit)
            if mark.question?.answer != nil { mark.question = nil }
            ci = mark
        case .retried: if ci?.question?.answer != nil { ci?.question = nil }
        case .asked(let text):
            guard let head else { return }
            var mark = CIRule.chainMark(ci, head: head)
            mark.question = CIQuestion(text: text, head: head, jobs: jobs, at: time, byClaude: true)
            ci = mark
        case .noTurn(var mark, let key, let text):
            guard let head else { return }
            (mark.handledHead, mark.handled) = (head, key)
            mark.question = CIQuestion(
                text: text, head: head, jobs: jobs, at: time, byClaude: false)
            ci = mark
        case .quiet(let taken, let begun, let unsentRerun):
            ci = CIRule.keyBack(ci, taken)
            ci?.join(begun)
            if let unsentRerun, ci?.retrying == unsentRerun { ci?.retrying = nil }
            // Fix with Huginn was for that one time. An answer waits for the next click.
            ci?.asked = nil
        case .forYou(let taken, let waiting):
            ci = CIRule.keyBack(ci, taken)
            keepWaiting(waiting, adoptsKind: true)
        case .failed(let stop, let mayBeThere, let unread):
            guard let head else { return }
            ci = CIRule.chainMark(ci, head: head).failed(
                stop, on: head, jobs: jobs, mayBeThere: mayBeThere, unread: unread, at: time)
        case .stillUnread(let question): ci?.question = question
        }
    }

    // What a start of Bifrost does with a CI round or a conflict round that the last one left.
    enum TakeOver { case goesOn, startsAgain, over }

    mutating func takeOverCI(_ round: ActiveRound, at time: Date) -> TakeOver {
        switch round.phase {
        case .posting where round.fixSHA != nil: return .goesOn
        case .posting:
            // A re-run write can be on GitHub, so it never goes again, and the user checks the pull
            // request there.
            self.round = nil
            ci = CIRule.postingRerun(ci, head: round.headSHA, at: time)
            return .over
        case _ where round.stoppedByUser:
            self.round = nil
            ci = CIRule.stopped(ci, head: round.headSHA, at: time)
            return .over
        case .preparing:
            // The round never got its turn. The queued round saves the key again, so an end with no
            // try never puts back a spent key.
            ci = CIRule.untriedKey(ci, head: round.headSHA)
            return .startsAgain
        case .running: return .goesOn
        }
    }

    // A finished fix that's kept rather than pushed: its card, its place in the counts and the end
    // of the round. The save before a push counted a fix already. One that may be on the branch
    // joins the chain, and so does an unused one whose push had begun, as somebody may have taken
    // it off (CIRule.takenOff). A question that the round answered goes, and so does an old reason
    // to wait, since the round proved the copy clean. The result is false when no CI round runs
    // here any more, and then nothing changed.
    mutating func keepCIFix(
        _ held: HeldChange, _ fix: CIRoundRule.MadeFix, as kept: CIRoundRule.Kept,
        jobs: [String], taken: CISavedKey?, at time: Date
    ) -> Bool {
        guard round?.kind == .ci, var ci else { return false }
        var card = CIHold.card(held, fix, as: kept, at: time)
        if let old = CIHold.waiting(in: self)?.change.commit, old != held.commit {
            card.line = ProposalTexts.replacingUnused(card.line).cut(utf16: Question.maxLine)
        }
        if !fix.counted { ci.fixes += 1 }
        if ci.question?.answer != nil || ci.question?.fix == fix.commit { ci.question = nil }
        switch kept {
        case .maybePushed(let text):
            ci.join(fix.commit)
            if let text {
                ci.question = CIQuestion(
                    text: text, head: fix.head, jobs: jobs, at: time, byClaude: false)
            }
        case .waiting(.notOnBranch, _): ci.join(fix.commit)
        case .waiting, .unused: if fix.counted { ci.join(fix.commit) }
        }
        // A PR that opens again with the same failure gets a round for it, or the question about a
        // fix that was taken off.
        if case .unused(.closed) = kept { ci = CIRule.keyBack(ci, taken) ?? ci }
        self.ci = ci
        questions[CIHold.item] = card
        waiting = nil
        round = nil
        return true
    }
}

extension CIMark {
    // The answer of the user to the open question of the head. The key of the failure goes, so a
    // round that doesn't try it leaves the answer for the next poll. False when there's no such
    // question.
    mutating func answer(_ text: String, on head: CommitID) -> Bool {
        guard question?.head == head, question?.answer == nil else { return false }
        question?.answer = text
        if userHandles == head { userHandles = nil }
        clearKey(of: head)
        return true
    }

    // Try again on the question of a failed round: the one that round took comes back with its
    // answer, or nothing does. False when the mark asks something else by now.
    mutating func tryAgain(_ asked: CIQuestion) -> Bool {
        guard question == asked else { return false }
        question = asked.triedAgain
        clearKey(of: asked.head)
        return true
    }

    // The mark once the head has passed (CIRounds.endPassedCI). roundWaits: a queued round is there
    // to read the answer of the question.
    func afterPass(on head: String, roundWaits: Bool) -> CIMark {
        let ends = question?.answer == nil ? question?.fix == nil : !roundWaits
        guard retrying?.hex == head || (question?.head.hex == head && ends) else { return self }
        var mark = self
        mark.retrying = nil
        if ends { mark.question = nil }
        return mark
    }

    // The failure of the head is free again, so a poll can start a round for it.
    mutating func clearKey(of head: CommitID) {
        guard handledHead == head else { return }
        (handledHead, handled) = (nil, [])
    }

    // The mark after a round that failed: a question with the reason, which keeps an answer that
    // the round took so Try again can hand it over. An empty reason (a moved branch) asks nothing
    // and ends an answered question. A commit that GitHub may have joins the chain, so a failure
    // on it keeps the budget.
    fileprivate func failed(
        _ stop: CIStop, on head: CommitID, jobs: [String], mayBeThere: CommitID?,
        unread: CommitID?, at time: Date
    ) -> CIMark {
        var mark = self
        mark.join(mayBeThere ?? unread)
        // Nothing runs again that anybody could wait for.
        mark.retrying = nil
        if !stop.question.isEmpty {
            mark.question = CIQuestion(
                text: stop.question, head: head, jobs: jobs, at: time, byClaude: false,
                fix: unread, step: unread == nil ? stop.step : nil,
                answered: question?.taken(on: head))
        } else if question?.answer != nil {
            mark.question = nil
        }
        return mark
    }
}
