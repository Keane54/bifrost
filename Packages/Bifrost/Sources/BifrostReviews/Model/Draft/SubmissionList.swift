// A submission from your draft (docs/behaviour/reviews.md, "A submission"): one list of writes to
// GitHub in the order they go, with the text of each frozen at the click. It goes from the top and
// stops at the first one that isn't confirmed, so where it stands is worked out from the list and
// never saved beside it.
// - Before a write the one that goes is saved as sent. So after a crash there can be doubt about
//   one of them, and never a second one of it.
// - Only something that's been tried can turn up on GitHub. What was there before its first try is
//   never taken for it, however often it goes.
// - What went leaves the draft in the same save that confirms it. Until then the draft has it too,
//   so taking one out of the list loses nothing.
// - Only a click sends. Nothing here starts a write, and a saved list never goes by itself.
import BifrostFoundation
import Foundation

// MARK: - What goes

// The decision of a review. An approval has the comparison that was on the screen when it was
// chosen, so one without it doesn't compile, and as that's never saved, none outlives a restart.
package enum SubmissionDecision: Sendable, Equatable {
    case comment, requestChanges
    case approve(ComparisonShown)

    package var event: ReviewEvent {
        switch self {
        case .comment: .comment
        case .requestChanges: .requestChanges
        case .approve: .approve
        }
    }
}

// Why a draft can't be submitted as it is. Nothing went.
package enum SubmissionProblem: Error, Sendable, Equatable {
    // The text of notLooked. You're looking at a comparison by then, so it doesn't say you haven't.
    package static let otherChanges =
        "The changes aren't the ones you chose to approve. Look through them and choose Approve "
        + "again."

    case nothingToSend
    // It has comments or a summary, and nobody chose what they are.
    case noDecision
    case needsSummary
    // A finished comment or reply with no text.
    case blank(UUID)
    // GitHub refuses a text of this length. nil: the summary.
    case tooLong(UUID?)
    case ownPR
    // Comments whose lines aren't surely the ones on the screen (ReviewDraft.notPlaced).
    case notPlaced([UUID])
    // Comments on lines GitHub takes none on. One of them makes it refuse the whole review.
    case notInDiff([UUID])
    // Two replies in one conversation couldn't be told apart when an answer gets lost.
    case twoReplies(NodeID)
    // The comparison on the screen was of something else than what's being approved.
    case notLooked
    // The draft has something only a later Bifrost can read. An approval leaves nothing unsaid
    // without your knowing it.
    case unread
    // The fixes of the draft haven't been put together on the head that's on the screen.
    case fixesNotReady
    // What they add or say may be something that shouldn't get out, and you haven't said it's fine.
    case mayHold(OutgoingCheck.Hit)
    // A reply is about a fix that isn't in the draft, so it could say that something's fixed.
    case fixNotIncluded(UUID)
}

// The fixes of a draft put together into one commit (FixWork.putTogether).
package struct MadeFixes: Sendable, Equatable {
    // As they were in the draft. With anything else in it by now, they're put together again.
    package var draft: [DraftFix]
    package var push: SentPush
    // What the look for secrets found in it, and whether you've seen that and want it to go.
    package var mayHold: OutgoingCheck.Hit?
    package var isAccepted = false

    package init(draft: [DraftFix], push: SentPush, mayHold: OutgoingCheck.Hit?) {
        self.draft = draft
        self.push = push
        self.mayHold = mayHold
    }
}

// Why the fixes of a draft don't go together into one commit. Nothing went. The text is the first
// line of the fix's commit message.
package enum FixProblem: Error, Sendable, Equatable {
    // Bifrost doesn't have it any more, or its card waits for something else than a push.
    case gone(NodeID)
    // It was made again since you put it in, and it isn't the same change any more.
    case changed(NodeID, String)
    // It doesn't come out the same on the head with the fixes before it.
    case doesNotFit(NodeID, String)
    case notRead
    case notNow(NotNowReason)
}

extension ReviewDraft {
    // How much of the draft goes with the next submission, and how much is still in an open box.
    // Everything that shows these numbers takes them from here.
    package var finishedCount: Int {
        comments.count(where: \.finished) + replies.count(where: \.finished) + fixes.count
            + (summary.trimmed().isEmpty ? 0 : 1)
    }
    // The same with the ticks that go, for the button and the list.
    package var readyCount: Int {
        let waiting = waitingReplies
        return finishedCount + resolves.count { !waiting.contains($0.conversation) }
    }
    // The conversations with a reply that isn't finished. A tick there waits for that reply.
    package var waitingReplies: Set<NodeID> {
        Set(
            replies.filter { !$0.finished && !$0.text.trimmed().isEmpty }.map(\.conversation))
    }
    package var unfinishedCount: Int {
        let open =
            comments.filter { !$0.finished }.map(\.text)
            + replies.filter { !$0.finished }.map(\.text)
        return open.count(where: { !$0.trimmed().isEmpty })
    }
}

extension Submission {
    // The list of what's finished in the draft, for the pull request as it is on the screen.
    // - mergeBases: the ones of the comparison on the screen, or none without one.
    // - fixes: the draft's fixes as one commit on that head. All the rest is then about that
    //   commit, so a comment has to be placed on it first.
    // - request: the people to ask for another look, as the sheet shows them.
    // - known: your finished reviews that the sheet knew of, without the ones that only hold
    //   replies.
    // - shows: whether GitHub takes a comment on those lines.
    // A tick on a conversation with an unfinished reply stays behind with that reply.
    package static func list(
        _ draft: ReviewDraft, _ decision: SubmissionDecision?, on now: PRNow,
        mergeBases: [CommitID], account: String, isOwn: Bool, known: [String],
        fixes: MadeFixes? = nil, request: [AskedReviewer] = [], at time: Date,
        shows: (DraftComment) -> Bool
    ) -> Result<Submission, SubmissionProblem> {
        let base = mergeBases.first
        let notes = draft.comments.filter(\.finished)
        let replies = draft.replies.filter(\.finished)
        for (id, text) in notes.map({ ($0.id, $0.text) }) + replies.map({ ($0.id, $0.text) }) {
            if text.trimmed().isEmpty { return .failure(.blank(id)) }
            if isTooLong(text) { return .failure(.tooLong(id)) }
        }
        if isTooLong(draft.summary) { return .failure(.tooLong(nil)) }

        var contents: [Operation.Content] = []
        var now = now
        if let alone = draft.repliesWithoutFix.first(where: \.finished) {
            return .failure(.fixNotIncluded(alone.id))
        }
        if !draft.fixes.isEmpty {
            guard let fixes, fixes.draft == draft.fixes, fixes.push.from == now.head else {
                return .failure(.fixesNotReady)
            }
            if let hit = fixes.mayHold, !fixes.isAccepted { return .failure(.mayHold(hit)) }
            contents.append(.push(fixes.push))
            now = PRNow(key: now.key, head: fixes.push.to, target: now.target, tip: now.tip)
        }
        let waiting = draft.waitingReplies
        // What a tick came with is only the draft's business.
        let resolves = draft.resolves.map {
            ResolveTick(conversation: $0.conversation, lastSeen: $0.lastSeen)
        }
        // The first of two ticks saw less, so it's the safe one.
        let ticks = Dictionary(
            resolves.map { ($0.conversation, $0) }, uniquingKeysWith: { first, _ in first })
        var answered: Set<NodeID> = []
        for reply in replies {
            guard answered.insert(reply.conversation).inserted else {
                return .failure(.twoReplies(reply.conversation))
            }
            contents.append(
                .reply(
                    SentReply(
                        conversation: reply.conversation, lastSeen: reply.lastSeen,
                        text: reply.text, draft: reply.id)))
            if let tick = ticks[reply.conversation], !waiting.contains(reply.conversation) {
                contents.append(.resolve(tick))
            }
        }
        for tick in resolves
        where !waiting.contains(tick.conversation) && answered.insert(tick.conversation).inserted {
            contents.append(.resolve(tick))
        }
        if case .approve? = decision, draft.hasUnread { return .failure(.unread) }
        let elsewhere =
            base.map { draft.notPlaced(on: now.head, base: $0) }
            ?? notes.filter { $0.anchor.commit != now.head || $0.anchor.place.side == .left }
        let unplaced = elsewhere.filter(\.finished).map(\.id)
        if !unplaced.isEmpty { return .failure(.notPlaced(unplaced)) }
        switch review(
            notes, draft.summary, decision, on: now, base: base, isOwn: isOwn, shows: shows)
        {
        case .failure(let problem): return .failure(problem)
        case .success(let review): if let review { contents.append(.review(review)) }
        }
        if !request.isEmpty { contents.append(.request(request)) }
        if contents.isEmpty { return .failure(.nothingToSend) }
        return .success(
            Submission(
                contents, account: account, commit: now.head, mergeBases: mergeBases,
                target: now.target, known: known, at: time))
    }

    // The review of the list, or nil when there's nothing for one to say.
    private static func review(
        _ notes: [DraftNote], _ summary: String, _ decision: SubmissionDecision?, on now: PRNow,
        base: CommitID?, isOwn: Bool, shows: (DraftComment) -> Bool
    ) -> Result<SentReview?, SubmissionProblem> {
        let summary = summary.trimmed().isEmpty ? "" : summary
        guard let decision else {
            return notes.isEmpty && summary.isEmpty ? .success(nil) : .failure(.noDecision)
        }
        switch decision {
        case .comment:
            if notes.isEmpty && summary.isEmpty { return .success(nil) }
        case .requestChanges:
            if isOwn { return .failure(.ownPR) }
            if summary.isEmpty { return .failure(.needsSummary) }
        case .approve(let shown):
            let look = shown.bases
            if isOwn { return .failure(.ownPR) }
            guard look.head == now.head, look.base.branch == now.target, let base,
                look.base.mergeBases.contains(base)
            else { return .failure(.notLooked) }
        }
        let comments = notes.map { note in
            let place = note.anchor.place
            return DraftComment(
                path: place.path, line: place.line, side: place.side, startLine: place.startLine,
                body: note.text)
        }
        let outside = zip(notes, comments).filter { !shows($1) }
        if !outside.isEmpty { return .failure(.notInDiff(outside.map(\.0.id))) }
        return .success(
            SentReview(
                decision.event, run: nil, findings: [], body: summary, comments: comments,
                notes: notes.map(\.id)))
    }

    private static func isTooLong(_ text: String) -> Bool {
        text.utf16.count > ReviewResult.maxReviewBody
    }
}

// MARK: - Where it stands

extension Submission {
    package enum Next: Sendable, Equatable {
        // Everything's on GitHub.
        case done
        // This one hasn't gone, and everything before it has.
        case notSent(Operation)
        // GitHub may have it, or only you can see it there. Only a read goes on from here.
        case inDoubt(Operation)
        // GitHub has something else than what was sent, and only you can say what that is.
        case differs(Operation)
        // It isn't a list this Bifrost can send. It may hold a kind or a state from a later one,
        // and a review of a run isn't a list (Submission.review).
        case unreadable
    }

    // Whether it has fixes that still have to be pushed.
    package var waitsForPush: Bool {
        operations.contains {
            guard case .push = $0.content else { return false }
            return $0.state == .notSent
        }
    }

    package var next: Next {
        guard isList else { return .unreadable }
        guard let first = operations.first(where: { $0.state != .confirmed }) else { return .done }
        return switch first.state {
        case .notSent: .notSent(first)
        case .differs: .differs(first)
        default: .inDoubt(first)
        }
    }

    // An approval is among what hasn't gone yet, so the next click needs a look.
    package var waitsForApproval: Bool {
        operations.contains { $0.state == .notSent && $0.review?.verdict == .approve }
    }

    // True when every part of it reads, it's in the order things go, and nothing after the first
    // one that isn't confirmed has been tried. Anything else was written by something this Bifrost
    // doesn't know, so it sends nothing of it.
    private var isList: Bool {
        guard !operations.isEmpty, Set(operations.map(\.id)).count == operations.count else {
            return false
        }
        var last = 0
        for (index, operation) in operations.enumerated() {
            guard let content = operation.content, content.kind == operation.kind,
                content.rank >= last, content.rank > last || content.rank == Self.replyRank
            else { return false }
            last = content.rank
            switch content {
            case .push(let push): if push.to != commit { return false }
            case .review(let review):
                if review.run != nil || review.notes.count != review.comments.count {
                    return false
                }
            case .reply, .resolve, .request: break
            }
            switch operation.state {
            case .notSent: if operation.githubID != nil { return false }
            case .sent, .unsure:
                if operation.sentAt == nil || operation.before == nil { return false }
            case .confirmed, .hidden, .differs: break
            case .other: return false
            }
            if index > 0, operations[index - 1].state != .confirmed, operation.state != .notSent {
                return false
            }
        }
        return true
    }

    private static let replyRank = 2
}

extension Submission.Operation.Content {
    // The order things go: nothing says "fixed" before the fix is there, an approval never goes
    // before the answers under it, and nobody's asked to look at something half answered.
    fileprivate var rank: Int {
        switch self {
        case .push: 1
        case .reply, .resolve: 2
        case .review: 3
        case .request: 4
        }
    }
}

// The numbers of an open submission, for its heading, the row and the button.
package struct SubmissionCount: Sendable, Equatable {
    package var sent: Int
    package var notConfirmed: Bool
    package var notSent: Int

    package init(sent: Int, notConfirmed: Bool, notSent: Int) {
        self.sent = sent
        self.notConfirmed = notConfirmed
        self.notSent = notSent
    }
}

// What an open submission holds of the draft. It can't be edited until it's settled.
package struct HeldBySubmission: Sendable, Equatable {
    // Comments and replies, by the ID they have in the draft.
    package var items: Set<UUID> = []
    // The ones it has something left for, a fix that isn't surely on the branch included.
    package var conversations: Set<NodeID> = []
    package var summary = false
    // The fixes of its push (DraftFix.id), until that's on the branch.
    package var fixes: Set<NodeID> = []
}

// What became of one write.
package enum SubmissionOutcome: Sendable, Equatable {
    // GitHub has it, with this ID if it gives one.
    case there(String?)
    // GitHub put it in your pending review, so nobody else sees it.
    case hidden(String)
    // GitHub refused it, in these words.
    case refused(String)
    // It surely isn't there.
    case missing
    // GitHub has something else than what was sent. With an ID it's what this write made, and
    // without one it's something of yours that may be it.
    case differs(String?)
}

extension SavedReview {
    // nil when no submission is open. One that GitHub refused counts as not sent.
    package var submissionCount: SubmissionCount? {
        guard let submission, submission.isOpen else { return nil }
        var count = SubmissionCount(
            sent: 0, notConfirmed: submission.next == .unreadable, notSent: 0)
        for operation in submission.operations {
            switch operation.state {
            case .confirmed: count.sent += 1
            case .notSent: count.notSent += 1
            case .differs where operation.githubID != nil: count.sent += 1
            default: count.notConfirmed = true
            }
        }
        return count
    }

    package var held: HeldBySubmission {
        var held = HeldBySubmission()
        guard let submission, submission.isOpen else { return held }
        for operation in submission.operations where operation.state != .confirmed {
            switch operation.content {
            case .reply(let reply):
                held.items.insert(reply.draft)
                held.conversations.insert(reply.conversation)
            case .resolve(let tick): held.conversations.insert(tick.conversation)
            // One that differs with an ID has left the draft already.
            case .review(let review) where operation.githubID == nil:
                held.items.formUnion(review.notes)
                held.summary = held.summary || !review.body.isEmpty
            case .push(let push):
                held.fixes.formUnion(push.fixes.map(\.id))
                held.conversations.formUnion(push.fixes.map(\.id))
            case .review, .request, nil: break
            }
        }
        return held
    }

    // MARK: - The steps

    // Each step is a change for ReviewFiles.save, and gives false when the list isn't where the
    // caller thinks it is. Then nothing changes and nothing may go.

    // You clicked Submit. A second click finds the first one's list. Something you took out of a
    // list after a try counts as tried in this one too, so it's looked for before it goes.
    package mutating func start(_ list: Submission) -> Bool {
        guard submission?.isOpen != true, case .notSent = list.next else { return false }
        var list = list
        for index in list.operations.indices {
            guard let key = list.operations[index].key(in: list) else { continue }
            list.operations[index].before = tried[key]
        }
        send(list)
        return true
    }

    // The write of the operation goes once this is on disk. before: what's there of yours already,
    // your comments in that conversation or your reviews, so none of them is taken for it. Only the
    // first try counts, or one that turns up late would be taken for an old one and go twice.
    package mutating func willSend(_ id: String, before: [String], at now: Date) -> Bool {
        guard case .notSent(let next)? = submission?.next, next.id == id else { return false }
        change(id) {
            $0.state = .sent
            $0.sentAt = now
            $0.before = $0.before ?? before
            $0.reason = nil
        }
        return true
    }

    // Whoever doesn't need asking any more comes off the request. Nobody ever joins it.
    package mutating func asksOnly(_ people: [AskedReviewer], _ id: String) -> Bool {
        guard case .notSent(let next)? = submission?.next, next.id == id,
            case .request(let confirmed)? = next.content, !people.isEmpty,
            Set(people).isSubset(of: confirmed)
        else { return false }
        change(id) { $0.content = .request(people) }
        return true
    }

    // Something is known of the operation: from GitHub's answer, or from a read. No answer at all
    // changes nothing, as sent is what it stays. at: GitHub's time of a review. Without it the next
    // poll brings the review.
    package mutating func settle(
        _ id: String, _ outcome: SubmissionOutcome, at: Date? = nil
    ) -> Bool {
        guard let submission,
            let index = submission.operations.firstIndex(where: { $0.id == id })
        else { return false }
        let operation = submission.operations[index]
        switch (submission.next, outcome) {
        case (.inDoubt(operation), _): break
        // The look just before another try found that an earlier one got there after all. One
        // that's never been tried can't be there, whatever looks like it. A resolve and a request
        // can, as somebody else may have done it.
        case (.notSent(operation), .there), (.notSent(operation), .hidden):
            if operation.before == nil, !operation.isAnyones { return false }
        // A later read found it after all, or what looked like it has gone again.
        case (.differs(operation), .there) where operation.githubID == nil,
            (.differs(operation), .missing) where operation.githubID == nil:
            break
        // The read back of a review that went, as long as nothing has gone after it.
        case (let next, .differs(let found?))
        where next != .unreadable && operation.state == .confirmed && operation.githubID == found
            && submission.operations[(index + 1)...].allSatisfy { $0.state == .notSent }:
            break
        default: return false
        }
        switch outcome {
        case .there(let githubID):
            leaveDraft(operation, asEarlier: false)
            if let at, operation.review != nil {
                reviewed(submission.commit, submission.reviewedBase, at: at)
            }
            change(id) {
                $0.state = .confirmed
                $0.githubID = githubID ?? $0.githubID
            }
            if operation.push != nil, let made = githubID.flatMap(CommitID.init) {
                pushed(id, made)
            }
        case .hidden(let githubID):
            change(id) {
                $0.state = .hidden
                $0.githubID = githubID
            }
        case .refused(let reason): notSent(id, reason)
        case .missing: notSent(id, nil)
        case .differs(let githubID):
            // Your words may be nowhere else, so they stay as earlier text.
            if githubID != nil { leaveDraft(operation, asEarlier: true) }
            change(id) {
                $0.state = .differs
                $0.githubID = githubID
            }
        }
        return true
    }

    // You looked at what GitHub has in the place of the operation, and it's the one you sent. What
    // you typed stays as earlier text, as GitHub has other words.
    package mutating func isThere(_ id: String) -> Bool {
        guard case .differs(let next)? = submission?.next, next.id == id else { return false }
        if next.githubID == nil { leaveDraft(next, asEarlier: true) }
        change(id) { $0.state = .confirmed }
        return true
    }

    // You looked, and the comment or the review there isn't the one you sent. Two complete reads
    // have said by then that your own words aren't there (EmptyReads), so it can go again.
    package mutating func isNotThere(_ id: String) -> Bool {
        guard case .differs(let next)? = submission?.next, next.id == id, next.githubID == nil
        else { return false }
        notSent(id, nil)
        return true
    }

    // Take one that hasn't gone out of the list. The draft still has it. A reply takes its resolve
    // along, or the conversation would close without your answer. A push stays, as the replies
    // after it can say that something's fixed.
    package mutating func takeOut(_ id: String) -> Bool {
        guard let submission, submission.next != .unreadable,
            let operation = submission.operations.first(where: { $0.id == id }),
            operation.state == .notSent, let content = operation.content
        else { return false }
        if case .push = content { return false }
        if let key = operation.key(in: submission), let before = operation.before {
            tried[key] = before
        }
        var left = submission
        left.operations.removeAll { other in
            if other.id == id { return true }
            guard case .reply(let reply) = content, other.state == .notSent else { return false }
            guard case .resolve(let tick)? = other.content else { return false }
            return tick.conversation == reply.conversation
        }
        self.submission = left.operations.isEmpty ? nil : left
        return true
    }

    // Take everything that hasn't gone out of the list, so you can change the draft and submit it
    // again. What went stays as a receipt.
    package mutating func putBack() -> Bool {
        guard let list = submission, case .notSent = list.next else { return false }
        for operation in list.operations where operation.state == .notSent {
            // One that went along with its reply isn't in the list any more.
            _ = takeOut(operation.id)
        }
        // A push goes first, so if it hasn't gone, neither has anything else.
        if let left = submission, left.operations.allSatisfy({ $0.state == .notSent }) {
            submission = nil
        }
        return submission != list
    }

    // The push is on the branch as this commit. When GitHub signs it's another one than the one
    // that was sent, and what's left of the list is about that one.
    private mutating func pushed(_ id: String, _ made: CommitID) {
        change(id) {
            guard var push = $0.push else { return }
            push.to = made
            $0.content = .push(push)
        }
        submission?.commit = made
    }

    private mutating func notSent(_ id: String, _ reason: String?) {
        change(id) {
            $0.state = .notSent
            $0.sentAt = nil
            $0.githubID = nil
            $0.reason = reason
        }
    }

    private mutating func change(_ id: String, _ change: (inout Submission.Operation) -> Void) {
        guard var changed = submission,
            let index = changed.operations.firstIndex(where: { $0.id == id })
        else { return }
        change(&changed.operations[index])
        submission = changed
    }

    // What the operation carried goes out of the draft. Something you've changed since isn't what
    // went, so it stays.
    private mutating func leaveDraft(_ operation: Submission.Operation, asEarlier: Bool) {
        func isWord(_ text: String) -> Bool { !text.trimmed().isEmpty }
        if let submission, let key = operation.key(in: submission) {
            tried[key] = nil
        }
        switch operation.content {
        case .reply(let reply):
            draft.replies.removeAll { $0.id == reply.draft && $0.text == reply.text }
            if asEarlier { earlier.append(reply.text) }
        case .resolve(let tick):
            draft.resolves.removeAll { $0.conversation == tick.conversation }
        case .review(let review):
            // Your review is of what the agent said about this commit too, so nobody would miss
            // what you dismissed there. A result about another commit isn't what you reviewed.
            for run in runs where run.commit == submission?.commit {
                change(run: run.id) { $0.markSent() }
            }
            let sent = Dictionary(
                zip(review.notes, review.comments.map(\.body)), uniquingKeysWith: { $1 })
            draft.comments.removeAll { sent[$0.id] == $0.text }
            if draft.summary == review.body {
                draft.summary = ""
                summaryWent()
            }
            if asEarlier { earlier += review.texts.filter(isWord) }
        case .push(let push):
            // A reply or a tick that's still to go has nothing to wait for any more.
            for fix in push.fixes {
                draft.leaveOut(fix.id)
                for index in draft.resolves.indices where draft.resolves[index].fix == fix.id {
                    draft.resolves[index].fix = nil
                }
                for index in draft.replies.indices where draft.replies[index].fix == fix.id {
                    draft.replies[index].fix = nil
                }
            }
        case .request, nil: break
        }
    }
}

extension Submission.Operation {
    // Something that's just as done when somebody else did it.
    var isAnyones: Bool {
        switch content {
        case .resolve, .request: true
        case .push, .reply, .review, nil: false
        }
    }

    // Its name in SavedReview.tried: a reply by the one of the draft it was, and a review by its
    // commit, as a late one can only be on the same commit. The account is in it too. What was
    // there of yours says nothing about somebody else who signs in, and an old review of theirs
    // would be taken for this one. A resolve needs none, since doing it twice does no harm.
    func key(in submission: Submission) -> String? {
        let account = submission.account.lowercased()
        return switch content {
        case .reply(let reply): "\(account) reply \(reply.draft.uuidString.lowercased())"
        case .review: "\(account) review \(submission.commit.hex)"
        case .push, .resolve, .request, nil: nil
        }
    }
}

extension SentReview {
    // The summary and each comment with its place above it, as in SavedReview.earlier.
    fileprivate var texts: [String] {
        [body] + comments.map(\.placed)
    }
}
