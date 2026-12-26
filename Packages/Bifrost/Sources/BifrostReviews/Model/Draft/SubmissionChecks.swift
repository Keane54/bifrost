// The checks of a submission (docs/behaviour/reviews.md, "A submission"): what stops it before a
// write, and what a read says about a write that got no answer. They only judge what was read.
// "Not known" is never a yes: something that wasn't read, or not all of it, holds the write, and
// leaves one in doubt where it is.
import BifrostFoundation
import Foundation

// MARK: - Before a write

// How a conversation stands just before a write into it.
package enum ConversationStanding: Sendable, Equatable {
    case open
    case resolved
    // Somebody wrote there, or changed what they'd written, after what you'd seen (lastSeen).
    case newComment
    case gone
    case notKnown

    // By one complete read of the conversation. reply: the one this list has just made there, which
    // is no news. shown: the comments you've been shown since, each with its time then, and
    // isResolvedShown: you've been shown that it's resolved, and want to answer all the same.
    // GitHub's times are whole seconds. With two comments from the second of lastSeen nobody can
    // tell whether both were on the screen, so that holds until you've been shown them.
    package init(
        _ thread: PRThread, lastSeen: Date, reply: NodeID? = nil, shown: [NodeID: Date] = [:],
        isResolvedShown: Bool = false
    ) {
        var known = shown
        if let reply { known[reply] = .distantFuture }
        switch MayGo.of(
            thread, seen: lastSeen, known: known, isBroughtBack: isResolvedShown)
        {
        case .resolved: self = .resolved
        case .newComment: self = .newComment
        case .notKnown: self = .notKnown
        case .yes:
            let unclear = thread.comments.count {
                $0.changedAt == lastSeen && known[$0.id, default: .distantPast] < $0.changedAt
            }
            self = unclear > 1 ? .newComment : .open
        }
    }
}

// What one complete read says just before a write.
package struct SubmissionReading: Sendable, Equatable {
    package var fresh: FreshPR
    // The target's newest commit when the read began, which is the one Git looked at, or nil when
    // it isn't known. The fresh read comes last, so an approval needs its tip to be this one too.
    package var tip: CommitID?
    // The merge bases with that tip, by Git, and whether the tip in the look is still in the
    // target's history. nil: Git couldn't tell, or nobody asked it. An approval only needs these
    // when the tip isn't the one in the look, and a review with comments on old lines always needs
    // the first.
    package var bases: FullBases?
    package var isOnTop: Bool?
    // The IDs of your finished reviews, without the ones that only hold replies. nil: not read.
    package var reviews: [String]?
    package var conversations: [NodeID: ConversationStanding]

    package init(
        fresh: FreshPR, tip: CommitID?, bases: FullBases? = nil, isOnTop: Bool? = nil,
        reviews: [String]?,
        conversations: [NodeID: ConversationStanding] = [:]
    ) {
        self.fresh = fresh
        self.tip = tip
        self.bases = bases
        self.isOnTop = isOnTop
        self.reviews = reviews
        self.conversations = conversations
    }
}

// Why the next write doesn't go. It stays not sent, and so does everything after it.
package enum SubmissionHold: Error, Sendable, Equatable {
    case otherPR, otherAccount, closed, ownPR
    // Only the author pushes to a pull request from here, or asks somebody to look again.
    case notYours
    case pendingReview
    case newCommit(CommitID)
    // This list has pushed its commit, and GitHub still gives the pull request the one before.
    case notShown
    // The pull request is for another branch now.
    case targetChanged(String)
    // The target has the same name and another history.
    case targetRewritten
    // The target got another commit while this was being checked, so what Git said is about the one
    // before.
    case targetMoved
    // The merge base is another one than the list was made with, so the changes aren't the ones you
    // saw then.
    case basesChanged
    case targetNotKnown
    case severalBases
    // No comparison of this commit with this target has been on the screen since Bifrost started.
    case notLooked
    // A review of yours that wasn't there when the sheet opened, or nil when they weren't read.
    case otherReview(String?)
    case conversation(NodeID, ConversationStanding)
    // The checks don't let the approval go, or it's there already.
    case approval(ApproveRefusal)
    // Nobody you said yes to is asked for a review now, or still can be.
    case nobodyToAsk
}

// What a submission is doing now.
package enum SubmissionStep: Sendable, Equatable {
    // Something else of Bifrost's is still writing to the PR.
    case waiting
    case checking
    // The operation with this ID goes now.
    case sending(String)
}

// Why a submission isn't going on.
package enum SubmissionStop: Sendable, Equatable {
    // Sending is off in this Bifrost.
    case switchedOff
    // There's a fix in it, and pushing one is off.
    case fixesOff
    // A review or an approval from the list of pull requests is going out.
    case busy
    // There's a list already, with something left in it.
    case alreadyOpen
    case shut(SavedReview.Shut)
    // The record isn't on disk, so nothing went.
    case notSaved
    case readFailed(GitHubError)
    case held(SubmissionHold)
    // Something about the fixes stops their push (FixWork.refusal), so nothing went.
    case fixes(String)
    // GitHub's words.
    case refused(String)
    // One that was tried before may be there with other words.
    case mayBeThere
    // One that was tried before, and GitHub's answer doesn't say whether it's there.
    case cannotTell
    case notConfirmed
    // It was in doubt, and it surely isn't there.
    case notThere
    // It's in your pending review.
    case hidden
    case differs
    case unreadable
}

extension Submission {
    // Before the first write of a click everything that's left is checked, so a stop halfway takes
    // something that happened in those seconds. Before each further one only that one is.
    package enum CheckScope: Sendable {
        case everything, next
    }

    // Why nothing may go now, or nil. look: the comparison that's on the screen, nil when there's
    // none.
    package func hold(
        _ reading: SubmissionReading, of pr: PRKey, _ scope: CheckScope, look: FullBases?
    ) -> SubmissionHold? {
        let fresh = reading.fresh
        if fresh.key != pr { return .otherPR }
        if fresh.account.lowercased() != account.lowercased() { return .otherAccount }
        if fresh.state != .open { return .closed }
        // GitHub would put a reply in it, where nobody else sees it.
        if fresh.pending != nil { return .pendingReview }
        let left = operations.filter { $0.state != .confirmed }
        for operation in scope == .next ? Array(left.prefix(1)) : left {
            let hold: SubmissionHold? =
                switch operation.content {
                case .reply(let reply): conversationHold(reply.conversation, reading)
                // Somebody else may have resolved it, and then there's nothing to do.
                case .resolve(let tick)
                where reading.conversations[tick.conversation] == .resolved: nil
                case .resolve(let tick): conversationHold(tick.conversation, reading)
                case .push, .request:
                    fresh.author.lowercased() == account.lowercased()
                        ? operation.push == nil ? nil : commitHold(operation, reading, look: look)
                        : .notYours
                case .review: commitHold(operation, reading, look: look)
                case nil: nil
                }
            if let hold { return hold }
        }
        return nil
    }

    private func conversationHold(
        _ id: NodeID, _ reading: SubmissionReading
    ) -> SubmissionHold? {
        let standing = reading.conversations[id] ?? .notKnown
        return standing == .open ? nil : .conversation(id, standing)
    }

    // The checks of the push and of the review, which both name a commit. So another target only
    // matters to an approval.
    private func commitHold(
        _ operation: Operation, _ reading: SubmissionReading, look: FullBases?
    ) -> SubmissionHold? {
        let fresh = reading.fresh
        // Until the push of this list has gone, the head is the commit it goes on.
        let push = operations.first { $0.push != nil }
        let isPushed = push?.state == .confirmed
        let head = isPushed ? commit : push?.push?.from ?? commit
        if fresh.headSHA != head {
            return isPushed && fresh.headSHA == push?.push?.from
                ? .notShown : .newCommit(fresh.headSHA)
        }
        guard case .review(let review)? = operation.content else { return nil }
        guard let reviews = reading.reviews else { return .otherReview(nil) }
        if let other = reviews.first(where: { !known.contains($0) }) { return .otherReview(other) }
        // Old lines are lines of the merge base, so with another one they'd be other lines.
        if review.comments.contains(where: { $0.side == .left }) {
            guard let bases = mergeBases(reading), let base else { return .targetNotKnown }
            if bases.first != base { return .basesChanged }
        }
        if review.verdict == .comment { return nil }
        if fresh.author.lowercased() == account.lowercased() { return .ownPR }
        return review.verdict == .approve ? approvalHold(reading, look: look) : nil
    }

    // The merge bases of the commit with the target as it is now, or nil when they aren't known.
    private func mergeBases(_ reading: SubmissionReading) -> [CommitID]? {
        guard let tip = reading.tip, let bases = reading.bases, bases.head == commit,
            bases.tip == tip, bases.base.branch == reading.fresh.target
        else { return nil }
        return bases.base.mergeBases
    }

    // An approval says that this commit may go into that branch, so it needs a look at just that,
    // which still holds now, and an explicit pass of CI. The look has to start from the merge base
    // of the list, as another comparison you've opened since isn't the one you approved.
    private func approvalHold(
        _ reading: SubmissionReading, look: FullBases?
    ) -> SubmissionHold? {
        let fresh = reading.fresh
        guard let target else { return .targetNotKnown }
        if fresh.target != target { return .targetChanged(fresh.target) }
        guard let look, look.head == commit, look.base.branch == target else { return .notLooked }
        // No one diff tells the truth with more than one.
        if look.base.mergeBases.count > 1 { return .severalBases }
        guard look.base.mergeBases.count == 1, let tip = reading.tip else {
            return .targetNotKnown
        }
        if look.base.mergeBases.first != base { return .basesChanged }
        if tip != look.tip {
            guard let bases = mergeBases(reading), let isOnTop = reading.isOnTop else {
                return .targetNotKnown
            }
            if !isOnTop { return .targetRewritten }
            if bases != look.base.mergeBases { return .basesChanged }
        }
        guard let last = fresh.tip else { return .targetNotKnown }
        if last != tip { return .targetMoved }
        if let refusal = ApproveGuard.checksRefusal(fresh) { return .approval(refusal) }
        return ToReviewRules.approvedOnHead(fresh.opinions, head: fresh.headSHA.hex)
            ? .approval(.alreadyApproved) : nil
    }
}

// MARK: - After a write with no answer

// A conversation as one read gives it.
package struct ConversationNow: Sendable, Equatable {
    package struct Comment: Sendable, Equatable {
        package var id: String
        package var author: String
        package var text: String
        // False in your pending review, where only you see it. nil when GitHub doesn't say.
        package var isVisible: Bool?

        package init(id: String, author: String, text: String, isVisible: Bool? = true) {
            self.id = id
            self.author = author
            self.text = text
            self.isVisible = isVisible
        }
    }

    package var isResolved: Bool?
    // The newest ones, oldest first. isWhole: from the first one on.
    package var comments: [Comment]
    package var isWhole: Bool

    package init(isResolved: Bool?, comments: [Comment], isWhole: Bool) {
        self.isResolved = isResolved
        self.comments = comments
        self.isWhole = isWhole
    }
}

// What one read says of an operation in doubt, or of one that's about to be tried again. A reply or
// a review that's never been tried is always missing, as one of yours that looks like it is older.
package enum SubmissionSight: Sendable, Equatable {
    case there(String?)
    case hidden(String)
    // The read was complete, and it isn't there as it was sent. Something else of yours is new
    // there, which could be it with other words.
    case changed
    // The read was complete, and it isn't there.
    case missing
    case notKnown

    // A reply is a comment of yours in that conversation that wasn't there before, with the same
    // text. Several of them count as one: the words are there. now: nil when the read failed.
    package static func reply(
        _ operation: Submission.Operation, by account: String, in now: ConversationNow?
    ) -> SubmissionSight {
        guard case .reply(let reply)? = operation.content, let now else { return .notKnown }
        guard let before = operation.before else { return .missing }
        // It got an ID when it fell into your pending review, so only that one is it.
        if let id = operation.githubID {
            guard let comment = now.comments.first(where: { $0.id == id }) else {
                return now.isWhole ? .missing : .notKnown
            }
            guard let isVisible = comment.isVisible else { return .notKnown }
            return isVisible ? .there(id) : .hidden(id)
        }
        let new = now.comments.filter {
            $0.author.lowercased() == account.lowercased() && !before.contains($0.id)
        }
        let text = OwnReview.plain(reply.text)
        let same = new.filter { OwnReview.plain($0.text) == text }
        if let visible = same.first(where: { $0.isVisible == true }) { return .there(visible.id) }
        if let first = same.first {
            return first.isVisible == nil ? .notKnown : .hidden(first.id)
        }
        // Somewhere it has to meet what was there before, or it may be further back.
        guard now.isWhole || now.comments.contains(where: { before.contains($0.id) })
        else { return .notKnown }
        return new.isEmpty ? .missing : .changed
    }

    // Doing a resolve twice does no harm, so how the conversation stands is the whole answer.
    package static func resolve(_ now: ConversationNow?) -> SubmissionSight {
        guard let isResolved = now?.isResolved else { return .notKnown }
        return isResolved ? .there(nil) : .missing
    }

    // Somebody GitHub lists as asked has been, whoever did it. requested: the IDs of everybody it
    // lists, or nil when they weren't all read.
    package static func request(
        _ people: [AskedReviewer], in requested: Set<NodeID>?
    ) -> SubmissionSight {
        guard let requested else { return .notKnown }
        return people.allSatisfy { requested.contains($0.id) } ? .there(nil) : .missing
    }

    // A review, by what it holds and what you had there before. One that only holds replies is
    // never it, and this list has just sent some. reviews: nil when the read failed. limit: the
    // most a read gives.
    package static func review(
        _ operation: Submission.Operation, on commit: CommitID, in reviews: [OwnReview]?,
        limit: Int
    ) -> SubmissionSight {
        guard case .review(let sent)? = operation.content, let reviews else { return .notKnown }
        guard let before = operation.before else { return .missing }
        let new = reviews.filter { !before.contains($0.id) }
        let whole = new.filter { !$0.isReply }
        let matches = whole.map { $0.matches(sent, on: commit) }
        if let found = matches.firstIndex(of: true) { return .there(whole[found].id) }
        // One whose comments didn't all come can be it.
        if matches.contains(nil) { return .notKnown }
        // With only new ones in a full read, the one that was sent can be behind them.
        if reviews.count >= limit && new.count == reviews.count { return .notKnown }
        return whole.contains { $0.mayBeSent(on: commit) } ? .changed : .missing
    }
}

// GitHub can take a moment to show what it has, so "it isn't there" is only believed after two
// complete reads at least half a minute apart, the first no sooner than that after the write. One
// that found something else of yours counts too, and the last one says whether you have to look at
// it. It's in memory only: after a restart the two reads start again.
package struct EmptyReads: Sendable {
    private var first: (operation: String, sentAt: Date, at: Date)?

    package init() {}

    // What the read that started at the time settles, or nil while it settles nothing.
    package mutating func outcome(
        of sight: SubmissionSight, for operation: Submission.Operation, at time: Date
    ) -> SubmissionOutcome? {
        let settled: SubmissionOutcome
        switch sight {
        case .there(let id):
            first = nil
            return .there(id)
        case .hidden(let id):
            first = nil
            return .hidden(id)
        case .notKnown:
            first = nil
            return nil
        case .changed: settled = .differs(nil)
        case .missing: settled = .missing
        }
        // A resolve can go again without harm.
        if case .resolve? = operation.content { return .missing }
        // One that a look found after it had counted as not sent has no time of its own.
        let sentAt = operation.sentAt ?? .distantPast
        guard time.timeIntervalSince(sentAt) >= Submission.settleTime else { return nil }
        guard let earlier = first, earlier.operation == operation.id, earlier.sentAt == sentAt
        else {
            first = (operation.id, sentAt, time)
            return nil
        }
        guard time.timeIntervalSince(earlier.at) >= Submission.settleTime else { return nil }
        first = nil
        return settled
    }
}
