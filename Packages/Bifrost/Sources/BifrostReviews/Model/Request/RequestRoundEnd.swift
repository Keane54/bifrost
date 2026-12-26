// What a request round changes in the state of its PR (docs/behaviour/reviews.md, "Request
// rounds"): the start of its turn, its result, and each way it can end. The services save these
// changes and do everything that needs git, GitHub or a session (RequestRound, RequestRounds and
// RoundWrites).
import BifrostFoundation
import BifrostSessions
import Foundation

// The checked result of a turn, with what Bifrost found out about it since.
struct RequestTaking {
    var outcome: RequestOutcome
    // The fresh read after the turn.
    var full: FullPR
    // The commit that Bifrost made of each change that waits for the user, by its owner.
    var held: [NodeID: Result<HeldChange, HeldFailure>] = [:]
    // What the outgoing check found in those, by owner.
    var found: [NodeID: OutgoingCheck.Hit] = [:]
    // The items of the round, oldest first.
    var order: [NodeID]
    // The fix goes through a commit that GitHub signs.
    var signed = false
    // The listed files as they were at the end of the turn, for a round with a fix.
    var stamps: [String: PathStamp]?

    // The held change a proposal needs: none for a kind that has none, the change the round made
    // for the item (or for the item its sameAs names), or why Bifrost couldn't keep it.
    func change(of plan: ProposalPlan, item: NodeID) -> Result<HeldChange?, HeldFailure> {
        let owner: NodeID
        switch plan.kind {
        case .change: owner = item
        case .sameChange(let other): owner = other
        case .ticket, .reply, .choices: return .success(nil)
        }
        switch held[owner] {
        case .success(let change)?: return .success(change)
        case .failure(let failure)?: return .failure(failure)
        case nil: return .failure(.git("The round has no held change for the item."))
        }
    }
}

extension PRState {
    // The turn of the round started: only now is its click spent, and are its items out of held.
    // seen: the items with the newest GitHub time of each.
    mutating func beginRequestTurn(
        _ session: SessionRow, head: CommitID, mergeBase: CommitID, token: String,
        seen: [NodeID: Date], taken: Set<NodeID>, at time: Date
    ) {
        guard var round else { return }
        round.phase = .running
        round.headSHA = head
        // The base of a request round is the merge base: the check of a "by" commit uses it.
        round.baseSHA = mergeBase
        round.shortID = session.shortId
        round.sessionID = SessionID(session.sessionId)
        round.token = token
        round.items = seen
        // The time limit counts from the start of the turn.
        round.startedAt = time
        self.round = round
        handleOlder = false
        handleCopilot = false
        spendRework(took: taken)
        held.removeAll { taken.contains($0) }
    }

    // The outcome of the round. A new outcome of an item ends its question. A Needs you item
    // gets a new question, with its place and the quote of the request, and so does a proposal,
    // with its summary as the text, its line and its ask, and either keeps the sentFrom mark of the
    // question it replaces; a No action item is handled, with the time that the round read as its
    // reply time. A proposal whose held change Bifrost couldn't keep holds its item instead, so Try
    // again works it again. The ticket keys come from the fresh read. The round goes to the posting
    // phase with the outbox of its writes, so the items of the writes wait in the outbox and no
    // round starts on them by itself. The result is why a held change couldn't be kept, for the
    // first one.
    mutating func takeRequestResult(_ result: RequestTaking, at time: Date) -> HeldFailure? {
        guard var round, round.kind == .request, let head = round.headSHA,
            let mergeBase = round.baseSHA
        else { return nil }
        let (outcome, full) = (result.outcome, result.full)
        let keys = TicketKeys.of(title: full.title, branch: full.headRef, body: full.body)
        var unkept: (items: [NodeID], failure: HeldFailure?) = ([], nil)
        // A mark that waited too long goes before any item reads it.
        pruneSentFrom(now: time)
        for item in outcome.items {
            // A reply of an earlier Apply may be on GitHub (Question.sentFrom), so the new
            // question of the item keeps that mark, and its Apply still looks before it posts.
            // An item with no new question (no action, or a held change the round can't keep)
            // keeps it aside for its next one.
            let sentFrom = questions[item.id]?.sentFrom ?? keptSentFrom[item.id]?.from
            keptSentFrom[item.id] = nil
            questions[item.id] = nil
            let until = round.items[item.id] ?? time
            switch item.outcome {
            case .noAction:
                handled[item.id] = Handled(at: time, lastReplyAt: until)
                keptSentFrom[item.id] = sentFrom.map { KeptSentFrom(from: $0, at: time) }
            case .needsYou(let text):
                questions[item.id] = Question.of(
                    text, item: item.id, full: full, at: time, seenUntil: until)
                questions[item.id]?.sentFrom = sentFrom
            case .proposal(let plan):
                let change: HeldChange?
                switch result.change(of: plan, item: item.id) {
                case .success(let made):
                    change = made
                case .failure(let failure):
                    unkept.items.append(item.id)
                    unkept.failure = unkept.failure ?? failure
                    keptSentFrom[item.id] = sentFrom.map { KeptSentFrom(from: $0, at: time) }
                    continue
                }
                questions[item.id] = Question.of(
                    plan.summary, ask: ProposalRules.ask(for: plan, held: change, keys: keys),
                    line: plan.line, item: item.id, full: full, at: time, seenUntil: until)
                questions[item.id]?.sentFrom = sentFrom
                questions[item.id]?.mayHold =
                    plan.mayHold ?? change.flatMap { result.found[$0.owner] }
                if change != nil { questions[item.id]?.checks = outcome.checks }
            case .fixed, .noFix:
                break
            }
        }
        // A conversation that somebody resolved during the turn makes its question start quiet,
        // and it's nothing to notify about.
        hear(full.prThreads)
        hold(unkept.items)
        outbox = OutboxRules.plan(
            outcome, order: result.order, full: full, seen: round.items, head: head,
            mergeBase: mergeBase, startedAt: time, signed: result.signed)
        outbox?.stamps = result.stamps
        if outcome.commit != nil { outbox?.checks = outcome.checks }
        round.phase = .posting
        self.round = round
        lastError = nil
        return unkept.failure
    }

    // A round that ends with no session: no item (its click is spent), or a closed PR. The error
    // of an earlier round stays.
    mutating func endRequestWithNoTurn(_ full: FullPR, trigger: RoundTrigger, spent: Bool) {
        readRequest(full)
        if spent {
            handleOlder = false
            handleCopilot = false
            // A rework round that finds nothing to take spent its own click: what's still
            // answered isn't work for any round. Any other round only spends what it took.
            if trigger == .rework { reworkOnly = false }
            spendRework(took: [])
        }
        round = nil
    }

    // The read time and the first Copilot review of the full read.
    mutating func readRequest(_ full: FullPR) {
        checkedAt = full.updatedAt ?? checkedAt
        firstCopilotReview = firstCopilotReview ?? full.firstCopilotReview
    }

    // A failed round: its items wait in held, the click is spent, and the row shows the reason with
    // Try again. So a failure never starts again by itself. A failure that only the user can clear
    // (changes that no round made) shows Requires attention with its reason instead, and Address
    // comments starts the round again. files: the changes that the safety net found, or that the
    // turn left in the copy (WaitsForYou.files). Those stop the next round before its turn, so the
    // row says that and offers to discard them, whatever ended this one.
    mutating func failRequest(_ failure: RoundFailure, hold items: [NodeID], files: [String]) {
        // A round that's posting saved its outcome already, so an answered item now is a
        // click that came after, which it never took.
        let took = round?.phase == .posting ? [] : items + (round?.items.keys.map { $0 } ?? [])
        spendRework(took: took)
        round = nil
        if failure.waitsForYou || !files.isEmpty {
            let shown = failure.waitsForYou ? failure : .changesNotOnGitHub
            keepWaiting(
                WaitsForYou(
                    reason: shown.message(for: .request), files: files,
                    kind: shown == .changesNotOnGitHub ? .unpushedRequest : .other),
                adoptsKind: false)
            lastError = nil
        } else {
            fail(failure, .request)
        }
        handleOlder = false
        handleCopilot = false
        hold(items)
    }

    // A good round: it clears with the error of an earlier round and an old reason to wait.
    mutating func endRequest() {
        guard round?.kind == .request else { return }
        round = nil
        lastError = nil
        waiting = nil
    }
}

extension RequestOutcome {
    // Why the round's fix waits for the user instead of going out, by the fresh read after the turn
    // and before any look at the branch: a change to a workflow never goes by itself, and nobody
    // needs a fix for conversations that somebody finished meanwhile. nil: it can go.
    func fixWaits(
        _ full: FullPR, viewer: String, posted: Set<NodeID>, seen: [NodeID: Date]
    ) -> String? {
        guard let commit else { return nil }
        if commit.paths.contains(where: { CommitFileRule.pathRefusal($0) == .workflow }) {
            return ProposalTexts.workflowFix
        }
        let isOver = ApplyNeed.isOver(
            fixedByRound, full: full, viewer: viewer, posted: posted, seen: seen)
        guard let isOver else { return ProposalTexts.uncheckedMeanwhile }
        return isOver ? ProposalTexts.finishedMeanwhile : nil
    }
}

extension Question {
    // The question of a Needs you item or a proposal for the panel: the text (a proposal's
    // summary), the ask and a proposal's line, the place of the item (the file and the line, or
    // the author of the comment) and the quote of the request. Each text is cut to its limit
    // before the save. The session only asks a plain question for a comment that wants it to
    // break its rules, so one with no other ask is stored as off-limits. Nobody waits for an answer
    // to a comment that's gone, so its question starts quiet.
    static func of(
        _ text: String, ask: Ask = .question(.offLimits), line: String? = nil, item: NodeID,
        full: FullPR, at time: Date, seenUntil: Date
    ) -> Question {
        guard let request = full.request(of: item) else {
            return Question(
                text: text, ask: ask, line: line, place: "A deleted comment", at: time,
                seenUntil: seenUntil, thread: full.truncated ? nil : .resolved)
        }
        let place: String
        if request.inThread, let thread = full.threads.first(where: { $0.thread.id == item }) {
            let path = thread.thread.path
            place = thread.thread.line.map { "\(path) line \($0)" } ?? path
        } else {
            place = "Comment from \(request.comment.author.login)"
        }
        let body = request.comment.body
        let quote =
            body.trimmed().isEmpty
            ? nil
            : body.utf16.count <= Question.maxQuote
                ? body : body.cut(utf16: Question.maxQuote - 1) + "\u{2026}"
        return Question(
            text: text, ask: ask, line: line, place: place.cut(utf16: Question.maxPlace),
            author: request.comment.author.login.cut(utf16: Question.maxAuthor), body: quote,
            url: request.comment.url.flatMap { Question.commentURL($0.absoluteString) },
            kind: request.inThread ? .thread : .comment, at: time, seenUntil: seenUntil)
    }
}
