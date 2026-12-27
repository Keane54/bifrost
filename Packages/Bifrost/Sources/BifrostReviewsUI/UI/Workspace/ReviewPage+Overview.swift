// What Overview asks of the page: the facts behind its rows, and where each of them takes you
// (docs/behaviour/review-window.md, "Overview" and "The rows").
import BifrostReviews
import BifrostSessions
import Foundation

extension ReviewPage {
    package var viewer: String { links.list().account ?? "" }

    package var needs: [MergeNeed] {
        // What it says about the branch isn't true any more once that has been updated or merged.
        guard let head = facts.head?.value, !isFromBeforeUpdate, mergedInto == nil else {
            return []
        }
        // An old answer proves as little as a part of one.
        var talk = facts.talk
        if facts.isTalkOld, case .whole(let pr, let at)? = talk { talk = .part(pr, at: at) }
        return MergeNeed.all(head, talk: talk, viewer: viewer, listed: listedChecks,
            listedConflict: listedConflict)
    }

    // Nothing of it could be read.
    package var isUnread: Bool {
        if case .unread? = facts.head, case .unread? = facts.talk { true } else { false }
    }

    // What the list last knew about the checks, when this window couldn't read them. The list, the
    // requirements and Checks then all say the same, with when it's from.
    package var listedChecks: MergeNeed? {
        guard let row, let checks = facts.head?.value?.read.checks, CIState(checks) == nil,
            checks.verdict != .noChecks
        else { return nil }
        let from = listedAt
        let said = ([row.reason] + row.others).first { $0.about == .checks }?.text
        return switch row.mark {
        case .failed: failedInList(said, from)
        case .running: MergeNeed(.running, "Checks running", from, about: .checks)
        case .passed, nil: nil
        }
    }

    private func failedInList(_ said: String?, _ from: String?) -> MergeNeed {
        var need = MergeNeed(.failed, said ?? "Checks failed", from, about: .checks)
        need.isNamed = said?.hasPrefix("Checks ") == false
        return need
    }

    // The same for a conflict.
    private var listedConflict: MergeNeed? {
        guard let row else { return nil }
        return ([row.reason] + row.others).first { $0.step == .resolve }
            .map { MergeNeed(.failed, $0.text, listedAt) }
    }

    private var listedAt: String? { links.list().lastPoll.map { "From \(clock($0))" } }

    func clock(_ date: Date) -> String {
        TimeText.clockOrDay(
            date.millisecondsSince1970, now: now.millisecondsSince1970, zone: zone)
    }

    // MARK: - The rows

    // This runs each time Overview is drawn, so it only looks at what's there already.
    func overviewRows(_ work: AgentWork?) -> [OverviewRow] {
        var huginn = OverviewRow.Huginn(work: work)
        huginn.verdict = findings.run?.verdict
        huginn.findings = findings.open.count
        huginn.hadFindings = findings.run?.findings.isEmpty == false
        return OverviewRow.all(
            standing, OverviewRow.Commits(pushed, now: now, zone: zone), replies, huginn: huginn)
    }

    // How the merge stands.
    private var standing: OverviewRow.Merge {
        var known = OverviewRow.Merge()
        switch facts.head {
        case nil: known.read = .loading
        case .unread?: known.read = .failed
        case .whole(_, let at)?, .part(_, let at)?:
            known.read = .done
            if facts.isHeadOld { known.from = "From \(clock(at))" }
        }
        let head = facts.head?.value?.read
        known.state = head?.state ?? row?.state ?? .open
        known.base = head?.baseRef ?? ""
        known.needs = needs
        known.outcome = mergeOutcome
        known.hasNext = mergedInto != nil && neighbour(1) != nil
        if ready.isDraft {
            known.isDraft = true
            known.draftMessage = ready.message
            known.draftNote = ready.note
        }
        known.update = branchUpdate
        known.hold = branchHold
        known.canUpdate = branchOffer == .offered
        if let way = mergeWay {
            known.isNext = true
            let next = row.flatMap { ([$0.reason] + $0.others).first { $0.step == .merge } }
            known.listed = next.flatMap { $0.isSaid ? nil : $0.text }
            if case .onGitHub(let note) = way { known.note = note }
        }
        if let talk = facts.talk?.value {
            known.changes = changes(talk)
            known.talk = talk.threads.first {
                !$0.thread.isResolved && !$0.thread.comments.isEmpty
            }.map { .conversation($0.thread.id) }
        }
        return known
    }

    // The newest commit says whether something was pushed after your review, and without it the
    // list does. The comparison comes later and only says what that is, so the row never comes or
    // goes with it.
    private var pushed: OverviewRow.Commits.Known {
        guard let pr, files.canChoose else { return .none }
        let isPushed =
            if case .known(let review) = links.saved(pr).reviewed, let head = facts.head?.value {
                head.read.head != review.commit
            } else {
                row.map { ([$0.reason] + $0.others).contains { $0.about == .commits } } ?? false
            }
        guard isPushed else { return .none }
        if let new = files.newCommits { return .all(new) }
        if files.changes == .failed || files.whyAll != nil { return .failed }
        return files.hasComparedNew ? .gone : .loading
    }

    private var replies: OverviewRow.Replies {
        var known = OverviewRow.Replies()
        if facts.isTalkOld, let at = facts.talk?.at { known.from = "From \(clock(at))" }
        let listed = row.flatMap { row in
            ([row.reason] + row.others).first { $0.about == .words }
        }
        if facts.talk?.value != nil {
            let all = waitingReplies
            known.all = all
            // Once all of it is there, one that isn't among them has been answered.
            guard !facts.hasAllTalk, let at = listed?.at, !all.contains(where: { $0.at >= at })
            else { return known }
        }
        known.listed = listed?.text
        return known
    }

    // What waits for an answer from you, the newest first. In your own that's each conversation
    // somebody else spoke last in, and in another's only the ones you're in. A bot that says
    // something after them hasn't answered for you.
    var waitingReplies: [OverviewRow.Reply] {
        guard let pr = facts.talk?.value else { return [] }
        let isOwn = row?.isYours == true
        let talks = pr.threads.compactMap { full -> OverviewRow.Reply? in
            let said = full.thread.comments
            guard !full.thread.isResolved,
                let last = said.last(where: { !$0.author.isBot }), !isViewer(last.author.login)
            else { return nil }
            let isAnswer = said.contains { isViewer($0.author.login) }
            guard isOwn || isAnswer else { return nil }
            let id = full.thread.id
            let started = writing.reply(in: id)
            return OverviewRow.Reply(
                id: id.text, author: last.author.login, isAnswer: isAnswer, at: last.createdAt,
                typed: last.body, thread: full, isStarted: started != nil,
                goal: started?.finished == false ? .answer(id) : .conversation(id))
        }
        return (talks + (isOwn ? comments(pr) : [])).sorted { $0.at > $1.at }
    }

    // GitHub doesn't say which one a comment on the whole answers, so yours answers all before it.
    private func comments(_ pr: FullPR) -> [OverviewRow.Reply] {
        let yours = pr.comments.filter { isViewer($0.author.login) }.map(\.createdAt).max()
        let said =
            pr.comments.map(PRText.said) + pr.reviews.filter(\.isComment).compactMap(PRText.said)
        return said.filter {
            !$0.isBot && !isViewer($0.author) && $0.at > yours ?? .distantPast
        }.map {
            OverviewRow.Reply(
                id: $0.id, author: $0.author, isAnswer: false, at: $0.at, typed: $0.typed,
                goal: .comment($0.id))
        }
    }

    // What somebody said when they asked for changes, or else the first thing they said about the
    // code. It isn't about the ones you've asked to look again since.
    private func changes(_ pr: FullPR) -> ReviewGoal? {
        let asked = Set(pr.requested.map { $0.lowercased() })
        return pr.decisions.lazy.filter {
            $0.state == .changesRequested && !$0.isBot && !self.isViewer($0.login)
                && !asked.contains($0.login.lowercased())
        }.compactMap { one -> ReviewGoal? in
            let review = pr.reviews.filter {
                $0.author.login == one.login && $0.state == .changesRequested
            }.max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
            if let review, !PRText.body(review.body).isEmpty { return .comment(review.id.text) }
            return pr.threads.first {
                !$0.thread.isResolved && $0.thread.comments.first?.author.login == one.login
            }.map { .conversation($0.thread.id) }
        }.first
    }

    private func isViewer(_ login: String) -> Bool { login.lowercased() == viewer.lowercased() }

    // Where a conversation is in the code as it is now.
    static func place(_ full: FullThread) -> FindingPlace? {
        guard !full.isOutdated, let line = full.thread.line else { return nil }
        return full.place ?? FindingPlace(path: full.thread.path, line: line, side: .right)
    }

    // Where a row or a line takes you. What's been said, what you've written and what the
    // agent has are all in Feedback.
    package func go(_ goal: ReviewGoal) {
        switch goal {
        case .review: section = .files
        case .sinceReview:
            files.showSinceReview()
            section = .files
        case .commit(let id):
            if let commit = steps.list.first(where: { $0.id == id }) { show(commit: commit) }
        case .commitFile(let id, let path):
            if let commit = steps.list.first(where: { $0.id == id }) {
                show(commit: commit, at: path)
            }
        case .conversation, .answer, .comment, .held, .proposals, .unused, .finding, .findings,
            .rules, .draft, .questions, .notes:
            showInFeedback(goal)
        case .fix(let id): open(fix: id)
        case .checks: section = .checks
        case .merge: openMerge()
        case .updateBranch: updateBranch()
        case .mergePR: pr.map(mergePR)
        case .next: neighbour(1).map(open)
        case .github: pr.map { links.openOnGitHub?($0) }
        case .session: openSession()
        case .submit: submitReview()
        case .requestReview: requestReview()
        case .makeReady: makeReady()
        }
    }

    // Goes to a conversation in the code. false: it isn't there to see, so Feedback shows it.
    package func showInCode(_ conversation: NodeID) -> Bool {
        guard let full = writing.thread(conversation), let place = Self.place(full) else {
            return false
        }
        talkFolds.fold(.inCode(conversation), false)
        return showInCode(place, .conversation(conversation))
    }

    // A finding you can get to in the code.
    func isInCode(finding id: String) -> Bool {
        guard let saved = findings.open.first(where: { $0.id == id }),
            case .placed(let place) = findings.spot(saved)
        else { return false }
        return isInCode(place)
    }

    // Since your review the left side is what you reviewed, so an old line isn't there.
    func isInCode(_ place: FindingPlace) -> Bool {
        files.row(place.path) != nil
            && (place.side == .right || files.comparison?.scope != .sinceReview)
    }

    func showInCode(_ place: FindingPlace, _ card: WritingCardID) -> Bool {
        guard isInCode(place) else { return false }
        section = .files
        files.go(to: place, takesFocus: true, card: card)
        return true
    }
}
