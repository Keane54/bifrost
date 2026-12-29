// Which group a pull request is in, and why (docs/behaviour/review-window.md, "The list"). The rows
// of the Reviews panel already know what's ignored, paused and running, so these rules start from
// them, and take the facts they don't carry from the poll's answer and the kept reviews.
import Foundation

// Everything the list is made from. The rules get nothing else, so as long as this is the same, so
// is the list. The settings, the holds and the work of an agent are in the rows already.
package struct PRQueueFacts: Sendable, Equatable {
    var toReview, mine, reviewed, closed: [ReviewRow]
    var answer: PollAnswer?
    var marks: [PRKey: ReviewedMark]
    var opened: [PRKey: Date]
    // When each snooze ends, as this Mac writes a time. That can change with no change to a row.
    var snoozes: [PRKey: String]

    package init(
        toReview: [ReviewRow], mine: [ReviewRow], reviewed: [ReviewRow], closed: [ReviewRow],
        answer: PollAnswer?, state: ReviewsState
    ) {
        self.toReview = toReview
        self.mine = mine
        self.reviewed = reviewed
        self.closed = closed
        self.answer = answer
        marks = state.reviewed
        opened = state.opened
        snoozes = toReview.reduce(into: [:]) { times, row in
            guard case .toReview(.paused(let until)) = row.state else { return }
            times[row.id] = until.formatted(date: .omitted, time: .shortened)
        }
    }
}

extension PRQueue {
    package static func make(_ facts: PRQueueFacts) -> PRQueue {
        let answer = facts.answer
        // Yours come first. A team of yours can be asked for one of your own, and it's still yours.
        let pulls = (answer.map { $0.mine + $0.toReview } ?? []).map { ($0.key, $0) }
        let rules = PRQueueRules(
            viewer: answer?.viewer ?? "", pulls: Dictionary(pulls) { first, _ in first },
            reviewed: facts.marks, opened: facts.opened, snoozes: facts.snoozes)
        var seen: Set<PRKey> = []
        let rows = (facts.mine + facts.toReview + facts.reviewed + facts.closed)
            .filter { seen.insert($0.id).inserted }
            .map(rules.row)
        let isPart =
            answer.map {
                $0.toReviewCut || $0.mineCut || !$0.errors.isEmpty || $0.dropped > 0
            } ?? false
        return PRQueue(rows, isPart: isPart)
    }
}

private struct PRQueueRules {
    let viewer: String
    let pulls: [PRKey: PullRequest]
    let reviewed: [PRKey: ReviewedMark]
    let opened: [PRKey: Date]
    let snoozes: [PRKey: String]
    static let notReady = PRReason("Not ready for review yet", icon: .state)

    func row(_ row: ReviewRow) -> PRQueueRow {
        switch row.state {
        case .toReview(let state): request(row, state)
        case .mine(_, let agent): own(row, agent)
        case .reviewed(let verdict): kept(row, verdict)
        case .closed(let closure, _): ended(row, closure)
        }
    }

    private func ended(_ row: ReviewRow, _ closure: PRClosure) -> PRQueueRow {
        let isMerged = closure == .merged
        var made = made(
            row, isMerged ? .merged : .closed,
            PRReason(
                isMerged ? "Merged" : "Closed",
                at: reviewed[row.id]?.closedAt ?? reviewed[row.id]?.updatedAt, icon: .state),
            actions: [.clear])
        made.state = isMerged ? .merged : .closed
        return made
    }

    // MARK: - A request

    private func request(_ row: ReviewRow, _ state: ToReviewState) -> PRQueueRow {
        let pr = pulls[row.id]
        var actions: [PRQueueRow.Action] = row.reviewable ? [.review] : []
        if row.reviewable, row.seenBefore != nil { actions.append(.fullReview) }
        if state == .queued || state == .trustNeeded { actions.append(.cancelReview) }
        if row.flash { actions.append(.snooze) }
        let yours = pr?.viewerReviews.compactMap(\.submittedAt).max()
        switch state {
        case .paused:
            let time = snoozes[row.id] ?? ""
            return made(
                row, .snoozed, PRReason("Snoozed until \(time)"), actions: actions + [.endSnooze])
        case .youApproved:
            return made(row, .reviewed, PRReason("You approved", at: yours, icon: .approved))
        case .youCommented:
            return made(row, .reviewed, PRReason("You commented", at: yours, icon: .talk))
        case .youRequestedChanges:
            return waits(row, .changes, PRReason("You requested changes", at: yours, icon: .failed))
        case .approvedByOthers, .newRequest, .draftReady, .reviewed, .newCommits, .failed,
            .waitingForYou, .trustNeeded, .reviewing, .queued, .teamRequest:
            break
        }
        var reasons: [PRReason] = []
        if row.pendingOnGitHub {
            reasons.append(PRReason("Pending review on GitHub", step: .review))
        }
        let again = pr?.viewerReviews.isEmpty == false
        let isTeam = pr?.isDirectRequest == false
        // Which of several teams is yours isn't in the answer.
        let teams = pr?.requestedTeams ?? []
        let team = teams.count == 1 ? teams.first : nil
        let asked =
            isTeam
            ? team.map { "For \($0)" } ?? "Team review requested"
            : again ? "Re-review requested" : "Review requested"
        reasons.append(
            PRReason(
                asked, at: pr?.requestedAt, step: again ? .reReview : .review, isSaid: !isTeam,
                icon: .person))
        // The first reason gives the step, and this is the first thing to say after it.
        if row.asks { reasons.insert(PRReason(RowText.asks.text, about: .input), at: 1) }
        // What a draft's checks say is for its author.
        let isDraft = pr?.isDraft == true
        var theirs: PRReason?
        if let pr, let changes = pr.changeRequestOnHead(besides: viewer) {
            let reason = Self.changes(changes.author.login, changes.submittedAt)
            // Being asked by name after that is about you, and so is a question of the agent's.
            let isAskedSince =
                pr.isDirectRequest && pr.requestedAt > changes.submittedAt ?? .distantPast
            if again, !isAskedSince, !row.asks, !isDraft {
                theirs = reason
            } else {
                reasons.append(reason)
            }
        }
        if let pr, pr.ci == .failing, !isDraft { reasons.append(failed(pr)) }
        switch state {
        case .draftReady where !row.pendingOnGitHub, .reviewed:
            reasons.append(PRReason(RowText.reviewReady, about: .findings))
        case .approvedByOthers: reasons.append(PRReason("Approved by others", icon: .approved))
        case .newCommits:
            var reason = PRReason("New commits since Huginn\u{2019}s review", about: .commits)
            reason.short = "New commits"
            reasons.append(reason)
        case .failed: reasons.append(PRReason(RowText.reviewFailed, icon: .agent))
        case .trustNeeded: reasons.append(PRReason(RowText.requiresTrust, icon: .agent))
        default: break
        }
        // One that waits for your answer doesn't go on by itself.
        let isWorking = (state == .reviewing || state == .queued) && !row.asks
        // It's its author's move, whatever else there is to say about it.
        if let theirs {
            return waits(
                row, .changes, theirs, others: reasons, isWorking: isWorking, actions: actions)
        }
        if isDraft {
            return self.made(
                row, .drafts, Self.notReady, others: reasons,
                isWorking: isWorking, actions: actions)
        }
        var made = yourMove(
            row, .forReview, reasons, isWorking: isWorking, actions: actions)
        made.part = state == .approvedByOthers ? 2 : isTeam ? 1 : 0
        return made
    }

    // MARK: - Your own

    private func own(_ row: ReviewRow, _ agent: ClaudeState) -> PRQueueRow {
        guard let pr = pulls[row.id] else { return waits(row, .review, PRReason("Waiting")) }
        let isWorking =
            switch agent {
            case .fixing, .resolvingConflicts, .fixingCI, .queued, .cloning, .retryingCI: true
            default: false
            }
        var reasons: [PRReason] = []
        if row.merge != nil {
            reasons.append(PRReason(RowText.conflictsResolved, step: .push, icon: .agent))
        } else if pr.mergeable == .conflicting {
            reasons.append(
                PRReason(
                    "Conflicts with \(pr.baseRef)", step: .resolve, isBad: true, icon: .branch))
        }
        if let changes = pr.changeRequest(besides: viewer) {
            reasons.append(
                PRReason(
                    "Changes requested", at: changes.submittedAt, step: .fix, about: .changes))
        }
        if pr.ci == .failing { reasons.append(failed(pr)) }
        reasons += work(agent, row)
        if let word = lastWord(pr) { reasons.append(word) }
        if !reasons.isEmpty {
            return yourMove(row, .needsAttention, reasons, isWorking: isWorking)
        }
        let approval = newestApproval(pr).map {
            PRReason(
                "Approved by \($0.author.login)", at: $0.submittedAt, step: .merge, icon: .approved)
        }
        let asked = pr.requestedUsers + pr.requestedTeams
        if canMerge(pr, agent) {
            // Where no review is required GitHub can let you merge before anybody has looked, so
            // the row says who hasn't yet.
            let reason =
                approval
                ?? asked.first.map { PRReason("Waiting for \($0)", step: .merge, icon: .person) }
                ?? PRReason("Ready to merge", step: .merge, isSaid: true, icon: .approved)
            // One of the older conversations can still be open, and only the window reads those.
            let more = pr.hasMoreThreads ? [PRReason("More conversations", about: .more)] : []
            return yourMove(row, .readyToMerge, [reason] + more, isWorking: false)
        }
        // Being behind only waits for you once nothing else is waited for.
        let isAskedFor = pr.reviewDecision == .reviewRequired
        let isDecided = pr.reviewDecision == .approved || asked.isEmpty
        if pr.mergeStatus == .behind, pr.ci != .running, !pr.isDraft, !isWorking, !isAskedFor,
            isDecided
        {
            let behind = PRReason("Behind \(pr.baseRef)", step: .update, icon: .branch)
            return yourMove(
                row, .needsAttention, [behind] + (approval.map { [$0] } ?? []), isWorking: false)
        }
        if pr.isDraft { return made(row, .drafts, Self.notReady, isWorking: isWorking) }
        let more = asked.count > 1 ? " and \(asked.count - 1) more" : ""
        let (wait, reason, detail): (PRWait, PRReason, String?) =
            if pr.ci == .running {
                (.checks, PRReason("Checks running", icon: .running), running(pr))
            } else if let first = asked.first {
                (.review, PRReason("Waiting for \(first)", icon: .person), first + more)
            } else if isAskedFor {
                (.review, PRReason(RowText.awaitingReview, icon: .person), nil)
            } else if pr.mergeStatus == .blocked {
                // GitHub doesn't say why.
                (.blocked, PRReason("Blocked on GitHub"), nil)
            } else if pr.mergeStatus == .unknown {
                (.conflicts, PRReason("Checking for conflicts", icon: .running), nil)
            } else if pr.mergeStatus == nil {
                (
                    .conflicts, PRReason("Waiting for GitHub", icon: .running),
                    "Merge status unavailable"
                )
            } else {
                (
                    .review, approval ?? PRReason(RowText.awaitingReview, icon: .person),
                    approval?.text
                )
            }
        return waits(row, wait, reason, for: detail, isWorking: isWorking)
    }

    // The agent leaves one from a fork alone, so GitHub's own word decides about that. Where you
    // can't write to the repository it's somebody else who merges it.
    private func canMerge(_ pr: PullRequest, _ agent: ClaudeState) -> Bool {
        switch agent {
        case .readyToMerge: true
        case .fork: pr.canWrite && MergeRule.offer(pr) != nil
        default: false
        }
    }

    // "6 of 9 running", when all of the checks are there to count.
    private func running(_ pr: PullRequest) -> String? {
        let checks = pr.checks.checks
        let running = checks.count { $0.outcome == .running }
        return pr.checks.cut || running == 0 ? nil : "\(running) of \(checks.count) running"
    }

    // What an agent's work wants from you.
    private func work(_ agent: ClaudeState, _ row: ReviewRow) -> [PRReason] {
        switch agent {
        // Something to pick from is a question, as there's nothing to look at yet.
        case .proposals(let proposals, let questions, _):
            asks(
                fixes: proposals - row.choices - row.replies - row.ticketEdits, row,
                questions: questions + row.choices)
        case .waitsForYou: [PRReason(RowText.requiresAttention, step: .reply, about: .input)]
        case .unpushedChanges, .unpushedComments, .unpushedCI:
            [PRReason(RowText.unpushed, icon: .agent)]
        case .askAgain: [PRReason(RowText.notApplied, icon: .agent)]
        case .error: [PRReason(RowText.agentError, icon: .agent)]
        case .trustNeeded: [PRReason(RowText.requiresTrust, icon: .agent)]
        case .fixing, .resolvingConflicts, .fixingCI, .queued, .cloning, .waiting, .retryingCI,
            .fork, .conflicts, .mergeReady, .readyToMerge:
            []
        }
    }

    private func asks(fixes: Int, _ row: ReviewRow, questions: Int) -> [PRReason] {
        [
            (
                fixes, "Fix ready", "\(fixes) fixes ready", PRStep.view,
                PRReason.About?.some(.fixes)
            ),
            (row.replies, "Reply ready", "\(row.replies) replies ready", .view, .replies),
            (
                row.ticketEdits, "Ticket edit ready", "\(row.ticketEdits) ticket edits ready",
                .view, .ticketEdits
            ),
            (questions, "1 question", "\(questions) questions", .reply, .questions),
        ].compactMap { count, one, many, step, about in
            count == 0 ? nil : PRReason(count == 1 ? one : many, step: step, about: about)
        }
    }

    // "lint failed", or a count. With only a part of the checks it says no more than that some did.
    private func failed(_ pr: PullRequest) -> PRReason {
        let failed = pr.checks.checks.filter(\.isFailed)
        let names = Set(failed.map { $0.name(among: failed) })
        let text =
            if pr.checks.cut || names.isEmpty {
                "Checks failed"
            } else if names.count == 1, let name = names.first {
                "\(name) failed"
            } else {
                "\(names.count) checks failed"
            }
        var reason = PRReason(text, step: .fix, isBad: true, about: .checks)
        if !pr.checks.cut, names.count == 1 { reason.short = "1 check failed" }
        return reason
    }

    // The newest approval that's still its author's latest word.
    private func newestApproval(_ pr: PullRequest) -> PRReview? {
        pr.decisions(besides: viewer).filter { $0.state == .approved }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }

    // The newest thing somebody said that you haven't answered: in a conversation that's still
    // open, where a bot's answer isn't yours, or a comment on the whole or the text of a review
    // that came after your own comment and after you last looked. A review that asks for changes
    // has a reason of its own.
    private func lastWord(_ pr: PullRequest) -> PRReason? {
        var words = pr.threads.compactMap { thread -> PRReason? in
            guard !thread.isResolved, let last = thread.comments.last(where: { !$0.author.isBot }),
                isSomebodyElse(last.author)
            else { return nil }
            let answers = thread.comments.contains { isYou($0.author) }
            return PRReason(
                "\(last.author.login) \(answers ? "replied" : "commented")", at: last.createdAt,
                step: .reply, about: .words)
        }
        let yours = pr.comments.filter { isYou($0.author) }.map(\.createdAt).max()
        let seen = max(yours ?? .distantPast, opened[pr.key] ?? .distantPast)
        let said =
            pr.comments.map { (author: $0.author, at: $0.createdAt) }
            + pr.reviews.filter(\.isComment).compactMap { review in
                review.submittedAt.map { (author: review.author, at: $0) }
            }
        words += said.filter { isSomebodyElse($0.author) && $0.at > seen }.map {
            PRReason("\($0.author.login) commented", at: $0.at, step: .reply, about: .words)
        }
        return words.max { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
    }

    private func isYou(_ author: Author) -> Bool {
        author.login.lowercased() == viewer.lowercased()
    }

    private func isSomebodyElse(_ author: Author) -> Bool { !author.isBot && !isYou(author) }

    // MARK: - One you've reviewed

    private func kept(_ row: ReviewRow, _ verdict: ReviewVerdict) -> PRQueueRow {
        let mark = reviewed[row.id]
        if verdict == .requestChanges {
            let asked = PRReason(
                "You requested changes", at: mark?.reviewedAt, isSaid: true, icon: .failed)
            guard row.since != nil else { return waits(row, .changes, asked, actions: [.clear]) }
            // There's something new to look at, so it's your move again.
            var commits = PRReason(
                "New commits since your review", step: .reReview, about: .commits)
            commits.short = "New commits"
            // Unless somebody has looked at it since, and wants more of the author first.
            if let changes = mark?.changes {
                return waits(
                    row, .changes, Self.changes(changes.by, changes.at), others: [commits, asked],
                    actions: [.clear])
            }
            var made = made(row, .forReview, commits, others: [asked], actions: [.clear])
            let seen = max(opened[row.id] ?? .distantPast, mark?.reviewedAt ?? .distantPast)
            made.isNew = mark.map { $0.updatedAt > seen } ?? false
            return made
        }
        let since = row.since.map { [PRReason($0.text)] } ?? []
        let (group, reason): (PRGroup, PRReason) =
            switch verdict {
            case .approve:
                (.reviewed, PRReason("You approved", at: mark?.reviewedAt, icon: .approved))
            // The time is the review's, as GitHub's answer has none for the dismissal.
            case .comment where mark?.isDismissed == true:
                (.reviewed, PRReason("Your dismissed review", at: mark?.reviewedAt, icon: .talk))
            case .comment, .requestChanges:
                (.reviewed, PRReason("You commented", at: mark?.reviewedAt, icon: .talk))
            }
        return made(row, group, reason, others: since, actions: [.clear])
    }

    // MARK: - The row

    private func yourMove(
        _ row: ReviewRow, _ group: PRGroup, _ reasons: [PRReason], isWorking: Bool,
        actions: [PRQueueRow.Action] = []
    ) -> PRQueueRow {
        let seen = opened[row.id] ?? .distantPast
        let reasons = reasons.map { reason in
            var reason = reason
            reason.isNew = reason.at.map { $0 > seen } ?? false
            reason.seen = seen
            return reason
        }
        var made = made(
            row, group, reasons[0], others: Array(reasons.dropFirst()), isWorking: isWorking,
            actions: actions)
        // One that can be merged without an approval has no time of its own, and the last change to
        // it can be anything.
        let newest =
            reasons.compactMap(\.at).max()
            ?? (group == .readyToMerge ? nil : pulls[row.id]?.updatedAt)
        made.isNew = newest.map { $0 > seen } ?? false
        return made
    }

    private static func changes(_ login: String, _ time: Date?) -> PRReason {
        PRReason("Changes requested by \(login)", at: time, icon: .failed)
    }

    private func waits(
        _ row: ReviewRow, _ wait: PRWait, _ reason: PRReason, others: [PRReason] = [],
        for detail: String? = nil, isWorking: Bool = false, actions: [PRQueueRow.Action] = []
    ) -> PRQueueRow {
        var made = made(
            row, .waiting, reason, others: others, isWorking: isWorking, actions: actions)
        (made.wait, made.waitsFor) = (wait, detail)
        return made
    }

    private func made(
        _ row: ReviewRow, _ group: PRGroup, _ reason: PRReason, others: [PRReason] = [],
        isWorking: Bool = false, actions: [PRQueueRow.Action] = []
    ) -> PRQueueRow {
        let pr = pulls[row.id]
        let mark: PRQueueRow.Mark? =
            switch pr?.ci {
            case .failing: .failed
            case .running: .running
            case .passed: .passed
            case nil: nil
            }
        var made = PRQueueRow(
            id: row.id, group: group, title: row.title,
            author: pr?.author ?? reviewed[row.id]?.author ?? "", isYours: row.tab == .mine,
            isDraft: pr?.isDraft ?? false, reason: reason, others: others, mark: mark,
            isWorking: isWorking, actions: actions)
        made.size = pr.map {
            PRQueueRow.Size(added: $0.additions, removed: $0.deletions, files: $0.changedFiles)
        }
        made.stamp = PRQueueRow.Stamp(
            updatedAt: pr?.updatedAt ?? reviewed[row.id]?.updatedAt, head: pr?.headSHA,
            checks: pr?.ci, mergeable: pr?.mergeable)
        return made
    }
}
