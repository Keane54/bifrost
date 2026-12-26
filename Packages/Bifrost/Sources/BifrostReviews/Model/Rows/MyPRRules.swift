// The rules of the My PRs tab (docs/behaviour/reviews.md, "The rows"): the open items of a PR,
// its review status, its reviewers with their colours, the Claude state and the order of the tab.
import BifrostFoundation
import Foundation

// The kind of an open item of a PR of the user.
package enum WorkItemKind: String, Sendable, Codable {
    case thread, comment
    case reviewBody = "review-body"
}

// The open items of a PR of the user, each in one list. Only a trusted human author gives an
// item: a thread that is not resolved, the body of a review that requests changes or comments,
// or a top-level comment. Of Copilot, only the threads count: the threads of the first Copilot
// review are like the threads of a person, and the threads of a later review wait for Address
// Copilot comments. Another bot, an outsider and the user never give an item.
package struct OpenItems: Sendable, Equatable {
    package struct Item: Sendable, Equatable {
        package var id: NodeID
        package var kind: WorkItemKind
    }

    // New work for a request round.
    package var work: [Item] = []
    // Items from before the start of new work, the held items of a failed round, and the known
    // items with a newer trusted comment from before the start of new work. They wait for Address
    // comments.
    package var older: [Item] = []
    // The threads of a later Copilot review. They wait for Address Copilot comments.
    package var laterCopilot: [Item] = []
    // The items with an open question. They wait for the answer of the user.
    package var questions: [Item] = []
    // The items that a write of the outbox names. The outbox sends or drops their writes first.
    package var posting: [Item] = []

    // The items of the lists of a PR. baseline holds the items that were open at the first turn-on,
    // and since is the start of new work: an item from before it is older. The first Copilot review
    // is the one that the state saved, so a deleted first review never makes a later review the
    // first. With none saved and reviews that lack some (reviewsCut), nobody knows which was the
    // first, so every Copilot thread waits for Address Copilot comments. posted holds the comments
    // Bifrost posted, which never count as the user's own answer in a thread (ThreadNeed).
    package init(
        threads: [PRThread], reviews: [PRReview], comments: [PRComment], viewer: String,
        state: PRState, baseline: Set<NodeID>, since: Date?, posted: Set<NodeID> = [],
        reviewsCut: Bool = false
    ) {
        let posting = Set(state.outbox?.posts.compactMap(\.item) ?? [])
        let held = Set(state.held)
        let firstCopilot =
            state.firstCopilotReview ?? (reviewsCut ? nil : Self.firstCopilotReview(reviews))
        func trustedAfter(_ comments: [PRComment], _ time: Date) -> Bool {
            comments.contains { Self.isTrustedHuman($0.author, viewer) && $0.createdAt > time }
        }
        // True when a trusted comment after the time is also new work: it is from the start of
        // new work on. So a comment from before the take-over or the confirm of the automatic
        // rounds never makes work by itself.
        func newWorkAfter(_ comments: [PRComment], _ time: Date) -> Bool {
            comments.contains { comment in
                Self.isTrustedHuman(comment.author, viewer) && comment.createdAt > time
                    && (since.map { comment.createdAt >= $0 } ?? true)
            }
        }
        // The place of an item that Bifrost knows from an earlier round. The first rule that
        // holds wins:
        // 1. A write of the outbox names the item.
        // 2. An open question with no trusted comment after it waits for the answer.
        // 3. A held item is older. An answered question that is held waits too.
        // 4. An answered question is work, but one whose conversation was resolved and reopened
        //    since is older: the answer was about something that was finished once.
        // 5. An open question with a newer trusted comment is older.
        // 6. A handled item stays handled, until a trusted comment after the last reply. Then it
        //    is older.
        // 7. Each older item of rules 3, 5 and 6 is work after Address comments, or after a trusted
        //    comment from the start of new work on that is after its mark: the full read of the
        //    failed round, the question or the last reply. Without Address comments it stays older
        //    when the user has answered that comment on GitHub.
        func known(_ id: NodeID, _ comments: [PRComment], answered: Bool = false) -> Place {
            if posting.contains(id) { return .posting }
            let question = state.questions[id]
            if let question, question.answer == nil, !trustedAfter(comments, question.seenUntil) {
                return .questions
            }
            // The time that a trusted comment must come after.
            let mark: Date?
            if held.contains(id) {
                mark = state.checkedAt
            } else if let question {
                if question.answer != nil {
                    return question.thread == .reopened && !state.handleOlder ? .older : .work
                }
                mark = question.seenUntil
            } else if let handled = state.handled[id] {
                // A handled item of the first release has no reply time: it stays handled.
                guard let reply = handled.lastReplyAt, trustedAfter(comments, reply) else {
                    return .handled
                }
                mark = reply
            } else {
                return .new
            }
            let reopened = !answered && (mark.map { newWorkAfter(comments, $0) } ?? false)
            return state.handleOlder || reopened ? .work : .older
        }
        // The place of a new item: older when it was open at the first turn-on, is from before the
        // start of new work or has the user's own answer on GitHub, unless the user clicked Address
        // comments.
        func fresh(_ id: NodeID, _ time: Date?, answered: Bool = false) -> Place {
            let before = if let since, let time { time < since } else { false }
            let waits = answered || baseline.contains(id) || before
            return !state.handleOlder && waits ? .older : .work
        }

        for thread in threads {
            guard thread.resolved != true, let opener = thread.comments.first else { continue }
            let human = Self.isTrustedHuman(opener.author, viewer)
            // Of a long thread only the newest comments are here, and any of them can count.
            let counts =
                thread.lacksFirst
                ? thread.comments.contains {
                    Self.isTrustedHuman($0.author, viewer) || Authors.isCopilot($0.author)
                } : human || Authors.isCopilot(opener.author)
            guard counts else { continue }
            let item = Item(id: thread.id, kind: .thread)
            let answered = ThreadNeed.of(thread, viewer: viewer, posted: posted) == .answered
            var place = known(item.id, thread.comments, answered: answered)
            if place == .new {
                if thread.lacksFirst {
                    // Who opened it isn't known, so the row shows it and it starts nothing by
                    // itself. A cut list has the whole PR read anyway (WorkRule.startsRound).
                    place = state.handleOlder ? .work : .older
                } else if human || (thread.reviewID != nil && thread.reviewID == firstCopilot) {
                    place = fresh(item.id, opener.createdAt, answered: answered)
                } else {
                    place = state.handleCopilot ? .work : .laterCopilot
                }
            }
            // The answer doesn't say whether it's resolved, so it counts as open but starts no
            // round, not even after Address comments.
            if thread.resolved == nil && place == .work { place = .older }
            add(item, place)
        }
        for review in reviews where Self.isTrustedHuman(review.author, viewer) {
            // An approval, a dismissed review and an empty body need no act.
            guard review.state == .changesRequested || review.state == .commented,
                !review.body.trimmed().isEmpty
            else { continue }
            let item = Item(id: review.id, kind: .reviewBody)
            let place = known(item.id, [])
            add(item, place == .new ? fresh(item.id, review.submittedAt) : place)
        }
        for comment in comments where Self.isTrustedHuman(comment.author, viewer) {
            let item = Item(id: comment.id, kind: .comment)
            let place = known(item.id, [])
            add(item, place == .new ? fresh(item.id, comment.createdAt) : place)
        }
    }

    // The list of an item, the mark of a handled item, or no record yet.
    private enum Place {
        case work, older, laterCopilot, questions, posting, handled, new
    }

    private mutating func add(_ item: Item, _ place: Place) {
        switch place {
        case .work: work.append(item)
        case .older: older.append(item)
        case .laterCopilot: laterCopilot.append(item)
        case .questions: questions.append(item)
        case .posting: posting.append(item)
        case .handled, .new: break
        }
    }

    // A trusted author who is not a bot: Copilot gives only threads.
    private static func isTrustedHuman(_ author: Author, _ viewer: String) -> Bool {
        !author.isBot && Authors.isTrusted(author, viewer: viewer)
    }

    // The Copilot review with the earliest submit time. A review that is not submitted does not
    // count. Of two reviews at one time, the first in the list wins.
    package static func firstCopilotReview(_ reviews: [PRReview]) -> NodeID? {
        var first: PRReview?
        for review in reviews where Authors.isCopilot(review.author) {
            guard let time = review.submittedAt else { continue }
            if let earlier = first?.submittedAt, earlier <= time { continue }
            first = review
        }
        return first?.id
    }
}

enum MyPRRules {
    static func rows(
        _ answer: PollAnswer, _ state: ReviewsState, _ config: ReviewsConfig,
        clones: CloneStates = CloneStates()
    ) -> [ReviewRow] {
        let baseline = Set(state.baseline)
        let since = state.fixFrom ?? state.turnedOnAt
        let posted = Set(state.posted.map(\.id))
        // With automatic rounds off, or with no consent yet, new work waits for Address comments
        // too.
        let autoFix = state.allowsAutoFix(config.autoFix)
        // With the CI work off, or with no consent, the CI question is hidden.
        let showsCI = state.allowsCIFix(config.fixCI)
        let rows = answer.mine.filter { !IgnoreRule.matches(config.ignore, $0.key.repo) }.map {
            pr -> (pr: PullRequest, row: ReviewRow, rank: Int) in
            let prState = state.prs[pr.key] ?? PRState()
            let items = OpenItems(
                threads: pr.threads, reviews: pr.reviews, comments: pr.comments,
                viewer: answer.viewer, state: prState, baseline: baseline, since: since,
                posted: posted, reviewsCut: pr.truncatedReviews)
            let status = Self.status(pr, viewer: answer.viewer, items: items)
            let ciQuestion = CIRule.visibleQuestion(pr, prState.ci, allowed: showsCI)
            let asks = Self.openAsks(prState, ciQuestion: ciQuestion)
            let claude = Self.claude(
                pr, prState, queue: state.queue, clones: clones,
                asks: (asks.proposals, asks.questions))
            let later = items.laterCopilot.count
            let unused = CIHold.hasUnused(in: prState) ? 1 : 0
            let open = Self.unanswered(
                items.older + (autoFix ? [] : items.work), pr, viewer: answer.viewer,
                posted: posted)
            let waiting = open.count
            let note = RowText.oldTarget(pr.checks, base: pr.baseRef)
            var checks = RowText.checksMark(failed: pr.failedChecks, ci: pr.ci)
            let tip = RowText.joined(checks?.tip, note)
            checks?.tip = tip
            var row = ReviewRow(
                id: pr.key, state: .mine(status, claude), repo: pr.key.repo.name, title: pr.title,
                dot: nil, tag: checks,
                review: RowText.status(status, cut: isCut(pr)),
                reviewers: reviewers(pr, viewer: answer.viewer),
                notes: [
                    later == 0 ? nil : RowText.laterCopilot(later),
                    waiting == 0 ? nil : RowText.older(waiting),
                    unused == 0 ? nil : RowText.unusedFixes(unused),
                    asks.quiet == 0 ? nil : RowText.unusedProposals(asks.quiet),
                ].compactMap { $0 },
                checks: pr.ci == .passed ? nil : prState.checksNote.flatMap(RowText.checksNote),
                status: RowText.claude(claude, heldUp: clones.heldUp.contains(pr.key)),
                head: pr.headSHA.isEmpty ? nil : String(pr.headSHA.prefix(7)),
                checksNote: note, waiting: waiting,
                laterCopilot: later,
                questions: asks.proposals + asks.questions, unusedFixes: unused,
                unusedProposals: asks.quiet,
                unsentUpdates: Self.hasUnsentUpdates(prState),
                unsavedFiles: prState.waiting?.fileCount ?? 0,
                next: prState.next,
                copyWaits: prState.waiting != nil && prState.lastError == nil,
                resolvable: Self.isResolvable(pr, prState, queue: state.queue),
                merge: Self.waitingMerge(pr, prState, queue: state.queue))
            let said = Self.said(open, pr, viewer: answer.viewer)
            (row.waitingFrom, row.waitingAt) = (said.from, said.at)
            (row.choices, row.replies, row.ticketEdits) = ProposalRules.openKinds(prState)
            return (pr, row, rank(status, claude))
        }
        // A row that needs the user first, then the groups of the status, then the last update
        // first, then the key.
        return rows.sorted { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            if left.pr.updatedAt != right.pr.updatedAt {
                return left.pr.updatedAt > right.pr.updatedAt
            }
            return left.pr.key < right.pr.key
        }.map(\.row)
    }

    // The items without the comments on the whole pull request, and the texts of reviews, that are
    // from before your own last comment there. A conversation says for itself who spoke last.
    private static func unanswered(
        _ items: [OpenItems.Item], _ pr: PullRequest, viewer: String, posted: Set<NodeID>
    ) -> [OpenItems.Item] {
        let yours = pr.comments.filter {
            $0.author.login.lowercased() == viewer.lowercased() && !posted.contains($0.id)
        }.map(\.createdAt).max()
        guard let yours else { return items }
        let answered = Set(
            pr.comments.filter { $0.createdAt < yours }.map(\.id)
                + pr.reviews.filter { $0.isComment && $0.submittedAt.map { $0 < yours } == true }
                .map(\.id))
        return items.filter { !answered.contains($0.id) }
    }

    // Who had the last word in each of these, the newest first, and when that was.
    private static func said(
        _ items: [OpenItems.Item], _ pr: PullRequest, viewer: String
    ) -> (from: [String], at: Date?) {
        let ids = Set(items.map(\.id))
        let threads = pr.threads.filter { ids.contains($0.id) }.compactMap { thread in
            thread.comments.last { $0.author.login.lowercased() != viewer.lowercased() }
        }
        let words =
            (threads + pr.comments.filter { ids.contains($0.id) }).map {
                (login: $0.author.login, at: $0.createdAt)
            }
            + pr.reviews.filter { ids.contains($0.id) }.compactMap { review in
                review.submittedAt.map { (login: review.author.login, at: $0) }
            }
        let newest = words.sorted { $0.at > $1.at }
        var from: [String] = []
        for word in newest {
            let name = word.login == Authors.copilotLogin ? "Copilot" : word.login
            if !from.contains(name) { from.append(name) }
        }
        return (from, newest.first?.at)
    }

    // The proposals and questions that wait for the user: the unanswered ones on comments
    // (ProposalRules.openCounts), with the CI question the row shows counted as one more question,
    // and the quiet ones beside them.
    private static func openAsks(_ prState: PRState, ciQuestion: CIQuestion?)
        -> (proposals: Int, questions: Int, quiet: Int)
    {
        let open = ProposalRules.openCounts(prState)
        return (open.proposals, open.questions + (ciQuestion == nil ? 0 : 1), open.quiet)
    }

    // True when Resolve conflicts can start a conflict round: GitHub says that the PR has
    // conflicts, the PR does not come from a fork, no round runs, no round of the user's side waits
    // in the queue, no writes wait (an outbox), and no finished merge waits, which Push merge and
    // Discard are for.
    static func isResolvable(_ pr: PullRequest, _ prState: PRState, queue: [QueueEntry]) -> Bool {
        pr.mergeable == .conflicting && isFree(pr, prState, queue: queue)
            && prState.conflict?.merge(for: pr) == nil
    }

    private static func isFree(_ pr: PullRequest, _ prState: PRState, queue: [QueueEntry]) -> Bool {
        !pr.isCrossRepository && prState.round == nil
            && !queue.contains { $0.pr == pr.key && $0.kind.isMine } && prState.outbox == nil
    }

    // The finished merge that waits for a click, while nothing else of the PR runs or waits. It's
    // still there while GitHub works out the conflicts again, and gone once there are none.
    static func waitingMerge(
        _ pr: PullRequest, _ prState: PRState, queue: [QueueEntry]
    ) -> WaitingMerge? {
        guard pr.mergeable != .mergeable, isFree(pr, prState, queue: queue),
            let mark = prState.conflict, let kept = mark.merge(for: pr)
        else { return nil }
        let reason =
            switch mark.outcome {
            case .resolved(let why), .failed(let why): why
            case .working, .pushed, .discarded: ""
            }
        return WaitingMerge(
            commit: kept.commit, head: mark.head, base: mark.base, branch: pr.headRef,
            target: pr.baseRef, files: kept.files, reason: reason.isEmpty ? nil : reason)
    }

    // True when the writes of a stopped round wait for Try again (a kept outbox), with no round.
    // An own outbox counts only when it waits for the user (a reason on the row): with no reason
    // its writes run now, or go on by themselves after a quit.
    static func hasUnsentUpdates(_ prState: PRState) -> Bool {
        guard prState.round == nil, let outbox = prState.outbox else { return false }
        return !outbox.own || prState.waitsForYou != nil
    }

    private static func rank(_ status: ReviewStatus, _ claude: ClaudeState) -> Int {
        if claude.needsTheUser { return 0 }
        return switch status {
        case .changesRequested: 1
        case .comments: 2
        case .pending, .drafted: 3
        case .approved: 4
        }
    }

    // The review status. The first rule that holds wins:
    // 1. Changes requested: a human reviewer's latest decision requests changes, and you haven't
    //    asked them to look again since.
    // 2. Comments: a thread is open in the work, the older items, the questions or the outbox.
    //    Only a thread counts: a review body or a top-level comment stays work, but does not
    //    change the status, so a "Thanks" never hides an approval.
    // 3. Approved: a human reviewer approved, and no thread is open.
    // 4. In draft: the PR is a draft on GitHub, and none of the rules above holds.
    // 5. Pending: each other case, also with no reviewer.
    // Copilot is never a reviewer here: its threads can give Comments, but never Approved.
    static func status(_ pr: PullRequest, viewer: String, items: OpenItems) -> ReviewStatus {
        if pr.changeRequest(besides: viewer) != nil { return .changesRequested }
        let lists = [items.work, items.older, items.questions, items.posting]
        if lists.joined().contains(where: { $0.kind == .thread }) { return .comments }
        if pr.decisions(besides: viewer).contains(where: { $0.state == .approved }) {
            return .approved
        }
        return pr.isDraft ? .drafted : .pending
    }

    // The requested reviewers, then the authors of the reviews, each one time and without the
    // user. Copilot shows as "Copilot".
    static func reviewers(_ pr: PullRequest, viewer: String) -> [Reviewer] {
        var names: [Reviewer] = []
        let logins =
            pr.requestedUsers + pr.reviews.map(\.author.login) + pr.decisions.map(\.author.login)
        for login in logins where login.lowercased() != viewer.lowercased() {
            let name = login == Authors.copilotLogin ? "Copilot" : login
            guard !names.contains(where: { $0.name == name }) else { continue }
            names.append(Reviewer(name: name, tone: tone(of: login, in: pr)))
        }
        return names
    }

    // The colour of a reviewer. The latest opinion decides: an approval is soft green and a
    // change request is red, until you ask them to look again. A later comment does not change it.
    // With no opinion, a comment is amber. A dismissed opinion, a request with no review and
    // Copilot are grey.
    private static func tone(of login: String, in pr: PullRequest) -> RowTone {
        guard login != Authors.copilotLogin else { return .dim }
        var latest: PRReview?
        var commented = false
        for review in pr.reviews + pr.decisions where review.author.login == login {
            if review.state == .commented { commented = true }
            guard review.state != .commented, review.state != .pending else { continue }
            let time = review.submittedAt ?? .distantPast
            if latest == nil || time >= latest?.submittedAt ?? .distantPast { latest = review }
        }
        switch latest?.state {
        case .approved?: return .green
        case .changesRequested?: return pr.isAsked(login) ? .dim : .red
        case nil: return commented ? .amber : .dim
        case .dismissed?, .commented?, .pending?: return .dim
        }
    }

    // What Claude does on the PR. The first rule that holds wins:
    // 1. A round runs: a request round works on its items, a conflict round resolves the
    //    conflicts and a CI round works on the failed checks.
    // 2. A round of the user's side waits in the queue. It waits for the clone of its repository
    //    while the clone runs, and for the trust of the user while the clone needs it.
    // 3. Proposals or questions wait for the user (asks, from openAsks, which counts the CI
    //    question the row shows).
    // 4. The work waits for the user: an own request that did not go, or changes that no round
    //    made.
    // 5. The last round failed.
    // 6. A re-run of the failed jobs of the head waits for its result.
    // 7. The PR comes from a fork.
    // 8. A finished merge waits to be pushed (waitingMerge), or GitHub says that the PR has
    //    conflicts. The row gives the reason of the failed attempt
    //    only when that attempt was on this head and this base, or keeps a merge for this head.
    // 9. GitHub says that the PR can merge now and no writes of Bifrost's own wait or run in an
    //    outbox (a round's, an Apply's or an own request's): the row offers the Merge button
    //    (MergeRule).
    // 10. Else Claude waits.
    static func claude(
        _ pr: PullRequest, _ prState: PRState, queue: [QueueEntry],
        clones: CloneStates = CloneStates(), asks: (proposals: Int, questions: Int)
    ) -> ClaudeState {
        if let round = prState.round {
            switch round.kind {
            case .review, .request: return .fixing(round.items.count)
            case .conflict: return .resolvingConflicts
            case .ci: return .fixingCI
            }
        }
        if queue.contains(where: { $0.pr == pr.key && $0.kind.isMine }) {
            let repo = pr.key.repo
            if clones.cloning.contains(repo) { return .cloning }
            return clones.needsTrust.contains(repo) ? .trustNeeded : .queued
        }
        if asks.proposals + asks.questions > 0 {
            return .proposals(
                proposals: asks.proposals, questions: asks.questions,
                reason: prState.lastError ?? prState.waiting?.reason)
        }
        if let waiting = prState.waiting {
            switch waiting.kind {
            case .unpushed: return .unpushedChanges
            case .unpushedRequest: return .unpushedComments
            case .askAgain: return .askAgain
            case .unpushedCI: return .unpushedCI
            case .other: return .waitsForYou(waiting.reason)
            }
        }
        if let reason = prState.lastError { return .error(reason) }
        if CIRule.isRetrying(pr, prState.ci) { return .retryingCI }
        if pr.isCrossRepository { return .fork }
        if let merge = waitingMerge(pr, prState, queue: queue) { return .mergeReady(merge.reason) }
        if pr.mergeable == .conflicting { return .conflicts(conflictFailure(pr, prState.conflict)) }
        if prState.outbox == nil, let offer = MergeRule.offer(pr) { return .readyToMerge(offer) }
        return .waiting
    }

    // The reason of a failed conflict attempt on the head and the base of the PR, or of one that
    // keeps a finished merge for the head (ConflictMark.holds), or nil. A
    // failure with no reason (a mark that Bifrost could not read in full) gives nil, so the row
    // shows the tip of Resolve conflicts.
    private static func conflictFailure(_ pr: PullRequest, _ mark: ConflictMark?) -> String? {
        guard let mark, mark.holds(pr), case .failed(let reason) = mark.outcome,
            !reason.isEmpty
        else { return nil }
        return reason
    }

    // True when a list of the PR can lack items: GitHub has more than the poll reads, or Bifrost
    // can't read the list.
    private static func isCut(_ pr: PullRequest) -> Bool {
        pr.truncatedThreads || pr.truncatedReviews || pr.truncatedComments || pr.truncatedChecks
    }
}
