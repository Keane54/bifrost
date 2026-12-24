// The rules of the outbox of a request round (docs/behaviour/reviews.md, "The push and the
// writes") over its stored form (Outbox): the plan of the writes of a checked outcome or of an
// Apply, the next unsent write, the text of each reply, the drop of the writes of a fix that did
// not go, the search for a reply that GitHub has already, the reviewers to ask again and the end
// of the outbox in the PR state. RoundWrites runs the writes in the order of the plan.
import BifrostFoundation
import Foundation

package enum OutboxRules {
    // A reply or a PR comment that Bifrost sent has a GitHub time after the start of the outbox.
    // The search also takes a time up to this long before the start, because the clock of GitHub
    // and the clock of this Mac can differ.
    package static let sentWindow = Duration.seconds(5 * 60)
    // The IDs of the writes that are not about one item: the names of their kinds, as in the
    // outboxes of the Electron app.
    package static let commitID = PlannedWrite.Kind.commit.rawValue
    package static let pushID = PlannedWrite.Kind.push.rawValue
    package static let rerequestID = PlannedWrite.Kind.rerequest.rawValue

    // The writes of a checked outcome, in their order: the fix commit and its push, then for each
    // item of the round (in its order) its reply and its resolve (a thread) or its PR comment with
    // the quote of the request (a top-level comment or the body of a review), then the new review
    // requests. A Fixed or No fix item gets writes; a No action or Needs you item gets none. An
    // item that the fresh read does not have gets none. signed: the fix goes through a commit
    // that GitHub signs; the outbox keeps the choice.
    package static func plan(
        _ outcome: RequestOutcome, order: [NodeID], full: FullPR, seen: [NodeID: Date],
        head: CommitID, mergeBase: CommitID, startedAt: Date, signed: Bool
    ) -> Outbox {
        var posts: [OutboxPost] = []
        if let commit = outcome.commit {
            posts.append(
                OutboxPost(
                    id: commitID, state: .todo,
                    write: .commit(paths: commit.paths, message: commit.message, commit: nil)))
            posts.append(
                OutboxPost(id: pushID, state: .todo, write: .push(commit: nil, signed: signed)))
        }
        let results = Dictionary(outcome.items.map { ($0.id, $0.outcome) }) { first, _ in first }
        var done: Set<NodeID> = []
        for item in order + outcome.items.map(\.id) where done.insert(item).inserted {
            let text: String?
            let by: CommitID?
            switch results[item] {
            case .fixed(let commit)?: (text, by) = (nil, commit)
            case .noFix(let reply)?: (text, by) = (reply, nil)
            default: continue
            }
            posts += answer(item, text: text, by: by, full: full)
        }
        posts.append(OutboxPost(id: rerequestID, state: .todo, write: .rerequest(logins: nil)))
        return Outbox(
            headSHA: head, mergeBase: mergeBase, startedAt: startedAt, seen: seen, posts: posts)
    }

    // The writes of an Apply of a proposal (ProposalApply), in the order of plan. A held change
    // brings its commit, made already, and its push, then each item gets a "Fixed by" reply and a
    // resolve, or a PR comment with the quote. A held reply gets the same writes with its text,
    // and no commit or push. Then the new review requests. An item that the fresh read doesn't
    // have gets no write, but seen keeps every item of the Apply. The outbox sits on the change's
    // base, or on the head of the read when there's no change. sent: the items whose answer may
    // be on GitHub from an earlier Apply, with that Apply's start. Their answers start as
    // sending and the outbox from the earliest of those starts, so the writes look on GitHub
    // for them before they post anything (RoundWrites).
    package static func planApply(
        items: [NodeID], change: HeldChange?, reply: String?, full: FullPR, seen: [NodeID: Date],
        startedAt: Date, signed: Bool, sent: [NodeID: Date] = [:]
    ) -> Outbox {
        var posts: [OutboxPost] = []
        if let change {
            posts.append(
                OutboxPost(
                    id: commitID, state: .done,
                    write: .commit(
                        paths: change.paths, message: change.message, commit: change.commit)))
            posts.append(
                OutboxPost(id: pushID, state: .todo, write: .push(commit: nil, signed: signed)))
        }
        let text = change == nil ? reply : nil
        var done: Set<NodeID> = []
        for item in items where done.insert(item).inserted {
            var writes = answer(item, text: text, by: nil, full: full)
            if sent[item] != nil, let first = writes.indices.first {
                switch writes[first].write {
                case .reply, .comment: writes[first].state = .sending
                default: break
                }
            }
            posts += writes
        }
        // A held CI fix answers no comment, so it asks nobody for a new review, the same as the
        // push its CI round would have made.
        if items.contains(where: { $0 != CIHold.item }) {
            posts.append(
                OutboxPost(id: rerequestID, state: .todo, write: .rerequest(logins: nil)))
        }
        let head = change?.base ?? full.headSHA
        let start = min(startedAt, sent.filter { items.contains($0.key) }.values.min() ?? startedAt)
        return Outbox(
            headSHA: head, mergeBase: head, startedAt: start, seen: seen, posts: posts,
            applying: true)
    }

    // The answer to one item: its reply and resolve for a thread, its PR comment with the quote
    // of the request for a top-level comment or a review body, and nothing for an item that the
    // read doesn't have. A nil text is the "Fixed by" text.
    private static func answer(_ item: NodeID, text: String?, by: CommitID?, full: FullPR)
        -> [OutboxPost]
    {
        if full.threads.contains(where: { $0.thread.id == item }) {
            return [
                OutboxPost(
                    id: "reply:\(item.text)", state: .todo,
                    write: .reply(item: item, text: text, by: by, comment: nil)),
                OutboxPost(id: "resolve:\(item.text)", state: .todo, write: .resolve(item: item)),
            ]
        }
        guard let request = full.request(of: item) else { return [] }
        return [
            OutboxPost(
                id: "comment:\(item.text)", state: .todo,
                write: .comment(
                    item: item, quote: ReplyText.quoted(request.comment.body), text: text, by: by,
                    comment: nil))
        ]
    }

    // Why the writes for the items must not go, by a fresh read (MayGo): GitHub doesn't say how one
    // of their conversations is, every one of them is resolved or gone, or one that isn't has a new
    // comment. nil: they may. One the user brought back counts as open (ThreadMark), also a change
    // whose comment is gone, but not a reply, which has nowhere to go. A comment outside a
    // conversation only has an edit that can be new. isNeeded: another conversation, which isn't
    // among the items, still waits for them.
    package static func refusal(
        _ items: some Collection<NodeID>, full: FullPR, questions: [NodeID: Question],
        seen: [NodeID: Date], known: [NodeID: Date], viewer: String, isNeeded: Bool = false
    ) -> RoundFailure? {
        var isNeeded = isNeeded || items.isEmpty
        var isGone = true
        var new: RoundFailure?
        for item in items {
            let isBroughtBack = questions[item]?.thread == .broughtBack
            guard let thread = full.prThreads.first(where: { $0.id == item }) else {
                let request = full.request(of: item)?.comment
                if request != nil || item == CIHold.item {
                    isNeeded = true
                } else if isBroughtBack, case .change? = questions[item]?.ask {
                    isNeeded = true
                }
                if let request, request.editedAt != nil,
                    MayGo.isNew(request, seen: seen[item], known: known)
                {
                    new = new
                        ?? newComment(request, seen: seen[item], known: known, viewer: viewer)
                }
                continue
            }
            isGone = false
            switch MayGo.of(
                thread, seen: seen[item], known: known, isBroughtBack: isBroughtBack)
            {
            case .notKnown, .newComment(nil): return .notChecked
            case .resolved: break
            case .newComment(let comment?):
                new = new ?? newComment(comment, seen: seen[item], known: known, viewer: viewer)
                isNeeded = true
            case .yes: isNeeded = true
            }
        }
        if let new { return new }
        return isNeeded ? nil : isGone ? .commentGone : .alreadyResolved
    }

    // The stop that shows a new comment. One that was there before, by when it was made or because
    // the user was shown it, can only be new by an edit.
    package static func newComment(
        _ comment: PRComment, seen: Date?, known: [NodeID: Date], viewer: String
    ) -> RoundFailure {
        .newComment(
            comment, isYours: comment.author.login.lowercased() == viewer.lowercased(),
            isEdit: known[comment.id] != nil || comment.createdAt <= seen ?? .distantPast)
    }

    // Whether nobody waits for a round's fix any more, by a fresh read: every item it's for is
    // resolved or deleted, or the user had the last word there since the round read it. Such a fix
    // goes on a card and never by itself. nil: GitHub doesn't say for one of them.
    package static func isOver(
        _ items: [NodeID], full: FullPR, viewer: String, posted: Set<NodeID>, seen: [NodeID: Date]
    ) -> Bool? {
        var isOver = !items.isEmpty
        for item in items {
            guard let thread = full.prThreads.first(where: { $0.id == item }) else {
                if full.request(of: item) != nil {
                    isOver = false
                } else if full.truncated {
                    return nil
                }
                continue
            }
            switch ThreadNeed.of(thread, viewer: viewer, posted: posted, since: seen[item]) {
            case .unknown: return nil
            case .open where thread.commentsCut: return nil
            case .open: isOver = false
            case .resolved, .answered: break
            }
        }
        return isOver
    }

    // The items of an applying outbox that ended whose conversations stay open after their reply,
    // since somebody had written there (RoundWrites).
    package static func leftOpen(_ outbox: Outbox) -> Set<NodeID> {
        let replied = Set(answers(outbox).filter { $0.value == .done }.keys)
        return Set(
            outbox.posts.compactMap { post in
                guard post.state == .dropped, case .resolve(let item) = post.write else {
                    return nil
                }
                return item
            }
        ).intersection(replied)
    }

    // The items of an applying outbox that ended which got no reply: their conversations were
    // resolved by then (RoundWrites), so the reply is done and has no comment, or the comment was
    // deleted, so there never was a reply.
    package static func unanswered(_ outbox: Outbox) -> Set<NodeID> {
        let replied = outbox.posts.compactMap { post -> NodeID? in
            switch post.write {
            case .reply(let item, _, _, _?), .comment(let item, _, _, _, _?): item
            default: nil
            }
        }
        return Set(outbox.seen.keys).subtracting(replied).subtracting([CIHold.item])
    }

    // The items of an applying outbox whose proposal went: its reply or PR comment is done, or,
    // for an item the fresh read didn't have, the push is done or there's no push. Applying one
    // of these again would post a second time, or push a change that's on the branch already.
    package static func applied(_ outbox: Outbox) -> Set<NodeID> {
        let pushes = outbox.posts.contains { if case .push = $0.write { true } else { false } }
        let pushed = !pushes || pushDone(outbox)
        let answered = answers(outbox)
        return Set(outbox.seen.keys.filter { answered[$0].map { $0 == .done } ?? pushed })
    }

    // The items of an applying outbox whose reply or PR comment is sending: GitHub may have it,
    // so the next Apply of the item looks for it first (Question.sentFrom).
    package static func maybeSent(_ outbox: Outbox) -> Set<NodeID> {
        Set(answers(outbox).filter { $0.value == .sending }.keys)
    }

    // The state of each item's reply or PR comment.
    private static func answers(_ outbox: Outbox) -> [NodeID: PostState] {
        var states: [NodeID: PostState] = [:]
        for post in outbox.posts {
            switch post.write {
            case .reply(let item, _, _, _), .comment(let item, _, _, _, _):
                states[item] = post.state
            default: break
            }
        }
        return states
    }

    // The index of the next write to run: the first that is not done or dropped.
    package static func next(_ outbox: Outbox) -> Int? {
        outbox.posts.firstIndex { $0.state == .todo || $0.state == .sending }
    }

    // True when the fix commit of the outbox is not made yet: the worktree holds Claude's fix, so
    // a stop must not reset it.
    package static func commitOpen(_ outbox: Outbox) -> Bool {
        outbox.posts.contains {
            if case .commit = $0.write { $0.state == .todo || $0.state == .sending } else { false }
        }
    }

    // True when a GitHub error of a read or a write would come again in each run, so the outbox
    // goes: GitHub refused the call (an HTTP 4xx status, or GraphQL errors with no result), and
    // not for one of its limits (a rate limit, or the limit of new comments: "was submitted too
    // quickly"). A failure of the network, a time limit, an answer that Bifrost can't read and a
    // missing gh or gh login keep the outbox for Try again.
    package static func lasts(_ error: GitHubError) -> Bool {
        guard case .refused(let line) = error else { return false }
        let text = line.lowercased()
        let limits = ["rate limit", "abuse detection", "submitted too quickly"]
        return !limits.contains { text.contains($0) }
    }

    // True when the post is a "Fixed by" text of the fix commit of the round: it needs the push.
    package static func needsPush(_ post: OutboxPost) -> Bool {
        switch post.write {
        case .reply(_, nil, nil, _), .comment(_, _, nil, nil, _): true
        default: false
        }
    }

    // True when the push of the fix is done.
    package static func pushDone(_ outbox: Outbox) -> Bool {
        outbox.posts.contains {
            if case .push = $0.write { $0.state == .done } else { false }
        }
    }

    // The commit the branch has after the push: the fix, a merge of it with new commits on the
    // branch, or the commit GitHub made for a signed fix. nil until the push is done, and with
    // no push at all.
    package static func pushedHead(_ outbox: Outbox) -> CommitID? {
        for post in outbox.posts {
            if case .push(let commit?, _) = post.write, post.state == .done { return commit }
        }
        return nil
    }

    // The commit that a "Fixed by" text names: the commit that GitHub made for a signed fix, else
    // the fix commit of the round. After a merge, the text names the fix commit, which the merge
    // holds.
    package static func fixCommit(_ outbox: Outbox) -> CommitID? {
        for post in outbox.posts {
            if case .push(let commit?, true) = post.write, post.state == .done { return commit }
        }
        for post in outbox.posts {
            if case .commit(_, _, let commit?) = post.write, post.state == .done { return commit }
        }
        return nil
    }

    // The text that a reply or a PR comment sends, with each mention broken, or nil when its
    // "Fixed by" text has no commit on GitHub yet. The quote of a PR comment comes first. The
    // quote was broken when the plan made it. The session's reply loses its AI credit here too
    // (Attribution), so a reply stored before the read took it out never posts it, and a reply
    // that was nothing but credit posts nothing.
    package static func body(of post: OutboxPost, in outbox: Outbox) -> String? {
        body(of: post, in: outbox, strip: true)
    }

    // Every text that GitHub can hold for a reply or a PR comment that a quit or an unknown
    // answer cut off: the body it sends now, and the body before the AI credit came out, which an
    // earlier version of Bifrost sent.
    package static func sentForms(of post: OutboxPost, in outbox: Outbox) -> [String] {
        let now = body(of: post, in: outbox, strip: true)
        let before = body(of: post, in: outbox, strip: false)
        return (before == now ? [now] : [now, before]).compactMap { $0 }
    }

    private static func body(of post: OutboxPost, in outbox: Outbox, strip: Bool) -> String? {
        let text: String?
        let by: CommitID?
        let quote: String
        switch post.write {
        case .reply(_, let reply, let commit, _): (text, by, quote) = (reply, commit, "")
        case .comment(_, let request, let reply, let commit, _):
            (text, by, quote) = (reply, commit, request)
        default: return nil
        }
        let sent: String
        if let text {
            sent = strip ? Attribution.strip(text) : text
            if sent.trimmed().isEmpty { return nil }
        } else if let commit = by ?? (pushDone(outbox) ? fixCommit(outbox) : nil) {
            sent = ReplyText.fixedBy(commit)
        } else {
            return nil
        }
        return ReplyText.comment(quote: quote, reply: ReplyText.breakMentions(sent))
    }

    // The fix has no commit and stays in the copy (RoundWrites.leaveFix): the commit, the
    // push, each write that needs the fix and is not done, and the resolve of each dropped reply
    // drop. The other writes stay.
    package static func dropFix(_ outbox: inout Outbox) {
        for index in outbox.posts.indices {
            let post = outbox.posts[index]
            switch post.write {
            case .commit, .push: outbox.posts[index].state = .dropped
            default:
                if needsPush(post) && post.state != .done { outbox.posts[index].state = .dropped }
            }
        }
        let droppedReplies = Set(
            outbox.posts.compactMap { post -> NodeID? in
                if case .reply(let item, _, _, _) = post.write, post.state == .dropped {
                    return item
                }
                return nil
            })
        for index in outbox.posts.indices {
            if case .resolve(let item) = outbox.posts[index].write, droppedReplies.contains(item) {
                outbox.posts[index].state = .dropped
            }
        }
    }

    // The comment of the viewer that holds the sent text, made at most sentWindow before the start
    // of the outbox, or nil. A reply that a quit or an unknown answer cut off is found this way,
    // so it never goes two times.
    package static func sentComment(
        _ body: String, in comments: [PRComment], viewer: String, since start: Date
    ) -> PRComment? {
        let from = start.addingTimeInterval(-Double(sentWindow.components.seconds))
        return comments.first {
            $0.author.login.lowercased() == viewer.lowercased() && $0.createdAt >= from
                && ReplyText.isSame($0.body, as: body)
        }
    }

    // The reviewers to ask for a new review: each person whose latest review requests changes,
    // with a user ID, who is not the viewer and not a bot (so never Copilot), whom GitHub does
    // not list as requested, who has no open item (open holds lower-case logins), whose threads
    // are all resolved, and whom Bifrost did not ask on this head commit.
    package static func reviewersToAsk(
        _ full: FullPR, viewer: String, open: Set<String>, asked: [String: CommitID]
    ) -> [FullPR.Decision] {
        let requested = Set(full.requested.map { $0.lowercased() })
        return full.decisions.filter { decision in
            let login = decision.login.lowercased()
            let threads = full.threads.filter {
                $0.thread.comments.first?.author.login.lowercased() == login
            }
            return decision.state == .changesRequested && !decision.isBot
                && decision.userID != nil && login != viewer.lowercased()
                && !requested.contains(login) && !open.contains(login)
                && threads.allSatisfy(\.thread.isResolved)
                && asked[decision.login] != full.headSHA
        }
    }

    // The lower-case logins of the reviewers with an open item: work, an older item, a question
    // or a later Copilot thread of the PR, or an item of the outbox with a write that is not
    // done (for example a fix that a conflict dropped). first: the read before the writes.
    package static func openLogins(
        _ full: FullPR, _ first: FullPR, _ outbox: Outbox, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> Set<String> {
        let items = OpenItems(
            threads: full.prThreads, reviews: full.reviews, comments: full.comments,
            viewer: viewer, state: state.prs[pr] ?? PRState(), baseline: Set(state.baseline),
            since: state.fixFrom ?? state.turnedOnAt, posted: Set(state.posted.map(\.id)))
        let ids =
            (items.work + items.older + items.questions + items.laterCopilot).map(\.id)
            + openItems(outbox)
        return Set(
            ids.compactMap {
                (full.request(of: $0) ?? first.request(of: $0))?.comment.author.login.lowercased()
            })
    }

    // Who an Apply of the change asks for a new review when all of it goes, for the question
    // before it. It's the plan of that Apply with every write done, put to the rules that choose
    // them then. They were never asked for a commit that isn't there yet, and a cut read asks
    // nobody (RoundWrites).
    package static func reviewersToAsk(
        after change: HeldChange, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> [FullPR.Decision] {
        let outbox = planApply(
            items: ProposalRules.sharing(change.commit, in: state.prs[pr] ?? PRState()),
            change: change, reply: nil, full: full, seen: [:], startedAt: .distantPast,
            signed: false)
        return reviewersToAsk(after: outbox, full, of: pr, viewer: viewer, in: state, asked: [:])
    }

    // The same for an Apply that posts a reply to the item and pushes nothing, so whoever was
    // asked for this commit already isn't asked again.
    package static func reviewersToAsk(
        afterReplyTo item: NodeID, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> [FullPR.Decision] {
        let outbox = planApply(
            items: [item], change: nil, reply: "", full: full, seen: [:],
            startedAt: .distantPast, signed: false)
        return reviewersToAsk(
            after: outbox, full, of: pr, viewer: viewer, in: state,
            asked: state.prs[pr]?.askedReviewers ?? [:])
    }

    private static func reviewersToAsk(
        after outbox: Outbox, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState, asked: [String: CommitID]
    ) -> [FullPR.Decision] {
        if full.truncated { return [] }
        var (state, after, outbox) = (state, full, outbox)
        guard outbox.posts.contains(where: { $0.id == rerequestID }) else { return [] }
        for index in outbox.posts.indices {
            outbox.posts[index].state = .done
            guard case .resolve(let item) = outbox.posts[index].write else { continue }
            for thread in after.threads.indices where after.threads[thread].thread.id == item {
                after.threads[thread].thread.resolved = true
            }
        }
        state.prs[pr, default: PRState()].outbox = outbox
        return reviewersToAsk(
            after, viewer: viewer,
            open: openLogins(after, full, outbox, of: pr, viewer: viewer, in: state),
            asked: asked)
    }

    // The people the sheet of a submission offers to ask again, on your own PR: whoever's latest
    // decision asks for changes or was dismissed, without you, bots and whoever GitHub has as
    // asked. GitHub doesn't say what a dismissed one was. Nobody when the read was cut, as then
    // somebody can be missing.
    package static func reviewersToOffer(_ full: FullPR, viewer: String) -> [AskedReviewer] {
        if full.truncated { return [] }
        let left = Set((full.requested + [viewer]).map { $0.lowercased() })
        return full.decisions.compactMap { decision in
            guard canLookAgain(decision.state), !decision.isBot, let id = decision.userID,
                !left.contains(decision.login.lowercased())
            else { return nil }
            return AskedReviewer(login: decision.login, id: id)
        }
    }

    // Whether somebody with that as their latest decision can be asked, for the sheet and right
    // before the request goes (SubmissionQueries.asked).
    package static func canLookAgain(_ decision: ReviewState) -> Bool {
        decision == .changesRequested || decision == .dismissed
    }

    // The writes to GitHub that are done, and all of them, with no commit and no dropped write.
    package static func counts(_ outbox: Outbox) -> (done: Int, total: Int) {
        let updates = outbox.posts.filter {
            if case .commit = $0.write { return false }
            return $0.state != .dropped
        }
        return (updates.count { $0.state == .done }, updates.count)
    }

    // The comments that Bifrost posted or found on GitHub: each done reply and PR comment with its
    // ID and its text.
    package static func posted(_ outbox: Outbox, pr: PRKey, at time: Date) -> [PostedComment] {
        outbox.posts.compactMap { post in
            guard post.state == .done, let body = body(of: post, in: outbox) else { return nil }
            switch post.write {
            case .reply(_, _, _, let id?), .comment(_, _, _, _, let id?):
                return PostedComment(id: id, pr: pr, body: body, at: time)
            default: return nil
            }
        }
    }

    // Each item whose writes are all done is handled, with the time that the round read as its
    // reply time, and leaves the held items. Each item with a dropped write and no write that
    // waits is held (for example a resolve that a newer trusted comment dropped), as at a drop of
    // the outbox (PRState.dropOutbox), so each end of the writes treats it the same way. An item
    // with a write that waits stays in the outbox. The result is the handled items.
    @discardableResult
    package static func settle(_ state: inout PRState, _ outbox: Outbox, now: Date) -> Set<NodeID>
    {
        var states: [NodeID: [PostState]] = [:]
        var order: [NodeID] = []
        for post in outbox.posts {
            guard let item = post.item else { continue }
            if states[item] == nil { order.append(item) }
            states[item, default: []].append(post.state)
        }
        let done = Set(states.filter { $0.value.allSatisfy { $0 == .done } }.keys)
        for item in done {
            state.handled[item] = Handled(at: now, lastReplyAt: outbox.seen[item] ?? now)
        }
        state.held.removeAll { done.contains($0) }
        state.hold(
            order.filter { item in
                let all = states[item] ?? []
                return all.contains(.dropped) && all.allSatisfy { $0 == .done || $0 == .dropped }
            })
        return done
    }

    // The items of the outbox with a write that is not done, in the order of the writes.
    package static func openItems(_ outbox: Outbox) -> [NodeID] {
        var seen: Set<NodeID> = []
        return outbox.posts.compactMap { post in
            guard let item = post.item, post.state != .done, seen.insert(item).inserted else {
                return nil
            }
            return item
        }
    }
}
