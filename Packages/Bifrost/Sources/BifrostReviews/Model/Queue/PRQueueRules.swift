// Which group a pull request is in, and why (docs/behaviour/review-window.md, "The list"). The rows
// of the Reviews panel already know what's ignored, paused and running, so these rules start from
// them, and take the facts they don't carry from the poll's answer and the kept reviews.
import Foundation

extension PRQueue {
    package static func make(
        toReview: [ReviewRow], mine: [ReviewRow], reviewed: [ReviewRow], closed: [ReviewRow],
        answer: PollAnswer?, state: ReviewsState
    ) -> PRQueue {
        let pulls = (answer.map { $0.toReview + $0.mine } ?? []).map { ($0.key, $0) }
        let rules = PRQueueRules(
            viewer: answer?.viewer ?? "", pulls: Dictionary(pulls) { first, _ in first },
            reviewed: state.reviewed, opened: state.opened)
        var seen: Set<PRKey> = []
        let rows = (toReview + mine + reviewed + closed)
            .filter { seen.insert($0.id).inserted }
            .map(rules.row)
        let sorted = rows.sorted { left, right in
            let (one, two) = (left.reason.at ?? .distantPast, right.reason.at ?? .distantPast)
            return one == two ? left.id < right.id : one > two
        }
        let isPart =
            answer.map {
                $0.toReviewCut || $0.mineCut || !$0.errors.isEmpty || $0.dropped > 0
            } ?? false
        return PRQueue(sorted, isPart: isPart)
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
        case .youApproved: return made(row, .reviewed, PRReason("Approved", at: yours))
        case .youCommented: return made(row, .reviewed, PRReason("Commented", at: yours))
        case .youRequestedChanges:
            return made(row, .waiting, PRReason(waiting("Changes requested", pr?.author)))
        case .approvedByOthers:
            return made(
                row, .waiting, PRReason(waiting("Approved by others", pr?.author)),
                actions: actions)
        case .newRequest, .draftReady, .reviewed, .newCommits, .failed, .waitingForYou,
            .trustNeeded, .reviewing, .queued, .teamRequest:
            break
        }
        var reasons: [PRReason] = []
        if row.pendingOnGitHub { reasons.append(PRReason("Pending review on GitHub")) }
        let again = pr?.viewerReviews.isEmpty == false
        let asked =
            pr?.isDirectRequest == false
            ? "Team review requested" : again ? "Re-review requested" : "Review requested"
        reasons.append(PRReason(asked, at: pr?.requestedAt))
        switch state {
        case .draftReady where !row.pendingOnGitHub, .reviewed:
            reasons.append(PRReason("Agent review ready"))
        case .newCommits: reasons.append(PRReason("New commits since the agent\u{2019}s review"))
        case .failed: reasons.append(PRReason("Agent review failed"))
        case .trustNeeded: reasons.append(PRReason("Repository isn\u{2019}t trusted yet"))
        default: break
        }
        return attention(
            row, reasons, isWorking: state == .reviewing || state == .queued, actions: actions)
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
        if pr.mergeable == .conflicting {
            reasons.append(PRReason("Has conflicts with \(pr.baseRef)"))
        }
        if let changes = latest(.changesRequested, pr) {
            reasons.append(PRReason("Changes requested", at: changes.submittedAt))
        }
        if pr.ci == .failing { reasons.append(PRReason(failed(pr.checks))) }
        reasons += work(agent).map { PRReason($0) }
        if let word = lastWord(pr) { reasons.append(word) }
        if !reasons.isEmpty { return attention(row, reasons, isWorking: isWorking) }
        let approval = latest(.approved, pr).map {
            PRReason("Approved by \($0.author.login)", at: $0.submittedAt)
        }
        if case .readyToMerge = agent {
            return made(row, .readyToMerge, approval ?? PRReason("Ready to merge"))
        }
        let reason: PRReason =
            if pr.ci == .running {
                PRReason("Checks running")
            } else if pr.isDraft {
                PRReason("Draft")
            } else if let person = pr.requestedUsers.first {
                PRReason("Waiting for \(person)")
            } else {
                approval ?? PRReason("Waiting for review")
            }
        return made(row, .waiting, reason, isWorking: isWorking)
    }

    // What an agent's work wants from you.
    private func work(_ agent: ClaudeState) -> [String] {
        switch agent {
        case .proposals(let fixes, let questions, _):
            [
                (fixes, "Fix ready to review", "\(fixes) fixes ready to review"),
                (questions, "1 question for you", "\(questions) questions for you"),
            ].compactMap { count, one, many in count == 0 ? nil : count == 1 ? one : many }
        case .waitsForYou: ["The agent needs you"]
        case .unpushedChanges, .unpushedComments, .unpushedCI: ["Changes not on GitHub yet"]
        case .askAgain: ["Ask the agent again"]
        case .error: ["The agent couldn\u{2019}t finish"]
        case .trustNeeded: ["Repository isn\u{2019}t trusted yet"]
        case .fixing, .resolvingConflicts, .fixingCI, .queued, .cloning, .waiting, .retryingCI,
            .fork, .conflicts, .readyToMerge:
            []
        }
    }

    // "lint failed", or a count. With only a part of the checks it says no more than that some did.
    private func failed(_ checks: HeadChecks) -> String {
        let names = Set(checks.checks.filter(\.isFailed).map(\.name))
        guard !checks.cut, let name = names.first else { return "Checks failed" }
        return names.count == 1 ? "\(name) failed" : "\(names.count) checks failed"
    }

    // The newest review of this kind that's still its author's latest word.
    private func latest(_ state: ReviewState, _ pr: PullRequest) -> PRReview? {
        pr.decisions.filter { $0.state == state && isSomebodyElse($0.author) }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }

    // The newest thing somebody said that you haven't answered: in a conversation that's still
    // open, or a comment on the whole that came after your own and after you last looked.
    private func lastWord(_ pr: PullRequest) -> PRReason? {
        var words = pr.threads.compactMap { thread -> PRReason? in
            guard !thread.isResolved, let last = thread.comments.last, isSomebodyElse(last.author)
            else { return nil }
            let answers = thread.comments.dropLast().contains { isYou($0.author) }
            return PRReason(
                "\(last.author.login) \(answers ? "replied" : "commented")", at: last.createdAt)
        }
        let yours = pr.comments.filter { isYou($0.author) }.map(\.createdAt).max()
        let seen = max(yours ?? .distantPast, opened[pr.key] ?? .distantPast)
        words += pr.comments.filter { isSomebodyElse($0.author) && $0.createdAt > seen }.map {
            PRReason("\($0.author.login) commented", at: $0.createdAt)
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
                (.waiting, PRReason(waiting("Changes requested", mark?.author)))
            case .approve: (.reviewed, PRReason("Approved", at: mark?.reviewedAt))
            case .comment: (.reviewed, PRReason("Commented", at: mark?.reviewedAt))
            }
        return made(row, group, reason, others: since, actions: [.clear])
    }

    // MARK: - The row

    private func attention(
        _ row: ReviewRow, _ reasons: [PRReason], isWorking: Bool,
        actions: [PRQueueRow.Action] = []
    ) -> PRQueueRow {
        var made = made(
            row, .needsAttention, reasons[0], others: Array(reasons.dropFirst()),
            isWorking: isWorking, actions: actions)
        let newest = reasons.compactMap(\.at).max() ?? pulls[row.id]?.updatedAt
        made.isNew = newest.map { $0 > opened[row.id] ?? .distantPast } ?? false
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
            case .passed, nil: nil
            }
        return PRQueueRow(
            id: row.id, group: group, title: row.title,
            author: pr?.author ?? reviewed[row.id]?.author ?? "", isYours: row.tab == .mine,
            reason: reason, others: others, mark: mark, isWorking: isWorking, actions: actions)
    }

    private func waiting(_ what: String, _ author: String?) -> String {
        guard let author, !author.isEmpty else { return what }
        return "\(what) \u{00b7} waiting for \(author)"
    }
}
