// Which group a pull request is in, and why (docs/behaviour/review-window.md, "The list"). The rows
// of the Reviews panel already know what's ignored, paused and running, so these rules start from
// them, and take the facts they don't carry from the poll's answer and the kept reviews.
import Foundation

extension PRQueue {
    package static func make(
        toReview: [ReviewRow], mine: [ReviewRow], reviewed: [ReviewRow], closed: [ReviewRow],
        answer: PollAnswer?, state: ReviewsState
    ) -> PRQueue {
        // Yours come first. A team of yours can be asked for one of your own, and it's still yours.
        let pulls = (answer.map { $0.mine + $0.toReview } ?? []).map { ($0.key, $0) }
        let rules = PRQueueRules(
            viewer: answer?.viewer ?? "", pulls: Dictionary(pulls) { first, _ in first },
            reviewed: state.reviewed, opened: state.opened)
        var seen: Set<PRKey> = []
        let rows = (mine + toReview + reviewed + closed)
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

    func row(_ row: ReviewRow) -> PRQueueRow {
        switch row.state {
        case .toReview(let state): request(row, state)
        case .mine(_, let agent): own(row, agent)
        case .reviewed(let verdict): kept(row, verdict)
        case .closed(let closure, _):
            made(
                row, .closed,
                PRReason(
                    closure == .merged ? "Merged" : "Closed",
                    at: reviewed[row.id]?.closedAt ?? reviewed[row.id]?.updatedAt),
                actions: [.clear])
        }
    }

    // MARK: - A request

    private func request(_ row: ReviewRow, _ state: ToReviewState) -> PRQueueRow {
        let pr = pulls[row.id]
        var actions: [PRQueueRow.Action] = row.reviewable ? [.review] : []
        if state == .queued || state == .trustNeeded { actions.append(.cancelReview) }
        if row.flash { actions.append(.snooze) }
        let yours = pr?.viewerReviews.compactMap(\.submittedAt).max()
        switch state {
        case .paused(let until):
            let time = until.formatted(date: .omitted, time: .shortened)
            return made(
                row, .snoozed, PRReason("Snoozed until \(time)"), actions: actions + [.endSnooze])
        case .youApproved: return made(row, .reviewed, PRReason("You approved", at: yours))
        case .youCommented: return made(row, .reviewed, PRReason("You commented", at: yours))
        case .youRequestedChanges:
            return made(row, .waiting, PRReason("You requested changes", at: yours))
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
                asked, at: pr?.requestedAt, step: again ? .reReview : .review, isSaid: !isTeam))
        if let pr, pr.ci == .failing { reasons.append(failed(pr)) }
        switch state {
        case .draftReady where !row.pendingOnGitHub, .reviewed:
            reasons.append(PRReason("Agent review ready", about: .findings))
        case .approvedByOthers: reasons.append(PRReason("Approved by others"))
        case .newCommits:
            var reason = PRReason("New commits since agent review", about: .commits)
            reason.short = "New commits"
            reasons.append(reason)
        case .failed: reasons.append(PRReason("Agent review failed"))
        case .trustNeeded: reasons.append(PRReason("Repository not trusted"))
        default: break
        }
        var made = yourMove(
            row, .forReview, reasons, isWorking: state == .reviewing || state == .queued,
            actions: actions)
        made.part = state == .approvedByOthers ? 2 : isTeam ? 1 : 0
        return made
    }

    // MARK: - Your own

    private func own(_ row: ReviewRow, _ agent: ClaudeState) -> PRQueueRow {
        guard let pr = pulls[row.id] else { return made(row, .waiting, PRReason("Waiting")) }
        let isWorking =
            switch agent {
            case .fixing, .resolvingConflicts, .fixingCI, .queued, .cloning, .retryingCI: true
            default: false
            }
        var reasons: [PRReason] = []
        if row.merge != nil {
            reasons.append(PRReason("Conflicts resolved, not pushed", step: .push))
        } else if pr.mergeable == .conflicting {
            reasons.append(
                PRReason("Conflicts with \(pr.baseRef)", step: .resolve, isBad: true))
        }
        // Once you've asked that person again, it's their move.
        let asked = Set(pr.requestedUsers.map { $0.lowercased() })
        if let changes = latest(.changesRequested, pr, besides: asked) {
            reasons.append(
                PRReason(
                    "Changes requested", at: changes.submittedAt, step: .fix, about: .changes))
        }
        if pr.ci == .failing { reasons.append(failed(pr)) }
        reasons += work(agent)
        if let word = lastWord(pr) { reasons.append(word) }
        if !reasons.isEmpty {
            return yourMove(row, .needsAttention, reasons, isWorking: isWorking)
        }
        let approval = latest(.approved, pr).map {
            PRReason("Approved by \($0.author.login)", at: $0.submittedAt, step: .merge)
        }
        if case .readyToMerge = agent {
            // Where no review is required GitHub can let you merge before anybody has looked, so
            // the row says who hasn't yet.
            let reason =
                approval
                ?? pr.requestedUsers.first.map { PRReason("Waiting for \($0)", step: .merge) }
                ?? PRReason("Ready to merge", step: .merge, isSaid: true)
            return yourMove(row, .readyToMerge, [reason], isWorking: false)
        }
        // Being behind only waits for you once nothing else is waited for.
        let isAskedFor = pr.reviewDecision == .reviewRequired
        let isDecided = pr.reviewDecision == .approved || pr.requestedUsers.isEmpty
        if pr.mergeStatus == .behind, pr.ci != .running, !pr.isDraft, !isWorking, !isAskedFor,
            isDecided
        {
            let behind = PRReason("Behind \(pr.baseRef)", step: .update)
            return yourMove(
                row, .needsAttention, [behind] + (approval.map { [$0] } ?? []), isWorking: false)
        }
        let reason: PRReason =
            if pr.ci == .running {
                PRReason("Checks running")
            } else if pr.isDraft {
                PRReason("Draft")
            } else if let person = pr.requestedUsers.first {
                PRReason("Waiting for \(person)")
            } else if isAskedFor {
                PRReason("Waiting for review")
            } else if pr.mergeStatus == .blocked {
                // GitHub doesn't say why.
                PRReason("Blocked on GitHub")
            } else if pr.mergeStatus == .unknown || pr.mergeStatus == nil {
                // It's still working out the conflicts or the checks.
                PRReason("Waiting for GitHub")
            } else {
                approval ?? PRReason("Waiting for review")
            }
        return made(row, .waiting, reason, isWorking: isWorking)
    }

    // What an agent's work wants from you.
    private func work(_ agent: ClaudeState) -> [PRReason] {
        switch agent {
        case .proposals(let fixes, let questions, _):
            [
                (
                    fixes, "Fix ready to review", "\(fixes) fixes ready to review", PRStep.view,
                    PRReason.About?.some(.fixes)
                ),
                (
                    questions, "1 question for you", "\(questions) questions for you", .reply,
                    .questions
                ),
            ].compactMap { count, one, many, step, about in
                count == 0 ? nil : PRReason(count == 1 ? one : many, step: step, about: about)
            }
        case .waitsForYou: [PRReason("Input needed", step: .reply, about: .input)]
        case .unpushedChanges, .unpushedComments, .unpushedCI: [PRReason("Unpushed changes")]
        case .askAgain: [PRReason("Change not applied")]
        case .error: [PRReason("Agent couldn\u{2019}t finish")]
        case .trustNeeded: [PRReason("Repository not trusted")]
        case .fixing, .resolvingConflicts, .fixingCI, .queued, .cloning, .waiting, .retryingCI,
            .fork, .conflicts, .mergeReady, .readyToMerge:
            []
        }
    }

    // "lint failed", or a count. With only a part of the checks it says no more than that some did.
    private func failed(_ pr: PullRequest) -> PRReason {
        let names = Set(pr.checks.checks.filter(\.isFailed).map(\.name))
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

    // The newest review of this kind that's still its author's latest word.
    private func latest(
        _ state: ReviewState, _ pr: PullRequest, besides others: Set<String> = []
    ) -> PRReview? {
        pr.decisions.filter {
            $0.state == state && isSomebodyElse($0.author)
                && !others.contains($0.author.login.lowercased())
        }
        .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }

    // The newest thing somebody said that you haven't answered: in a conversation that's still
    // open, or a comment on the whole that came after your own and after you last looked.
    private func lastWord(_ pr: PullRequest) -> PRReason? {
        var words = pr.threads.compactMap { thread -> PRReason? in
            guard !thread.isResolved, let last = thread.comments.last else { return nil }
            guard isSomebodyElse(last.author) else { return nil }
            let answers = thread.comments.dropLast().contains { isYou($0.author) }
            return PRReason(
                "\(last.author.login) \(answers ? "replied" : "commented")", at: last.createdAt,
                step: .reply, about: .words)
        }
        let yours = pr.comments.filter { isYou($0.author) }.map(\.createdAt).max()
        let seen = max(yours ?? .distantPast, opened[pr.key] ?? .distantPast)
        words += pr.comments.filter { isSomebodyElse($0.author) && $0.createdAt > seen }.map {
            PRReason(
                "\($0.author.login) commented", at: $0.createdAt, step: .reply, about: .words)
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
        let since = row.since.map { [PRReason($0.text)] } ?? []
        let (group, reason): (PRGroup, PRReason) =
            switch verdict {
            case .requestChanges:
                (.waiting, PRReason("You requested changes", at: mark?.reviewedAt))
            case .approve: (.reviewed, PRReason("You approved", at: mark?.reviewedAt))
            // The time is the review's, as GitHub's answer has none for the dismissal.
            case .comment where mark?.isDismissed == true:
                (.reviewed, PRReason("Your dismissed review", at: mark?.reviewedAt))
            case .comment: (.reviewed, PRReason("You commented", at: mark?.reviewedAt))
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
        made.size = pr.map { PRQueueRow.Size(added: $0.additions, removed: $0.deletions) }
        return made
    }
}
