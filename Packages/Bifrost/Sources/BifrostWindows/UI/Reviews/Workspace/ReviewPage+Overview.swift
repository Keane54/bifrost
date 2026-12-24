// What Overview asks of the page: what's behind each reason of the row, and where a point takes
// you (docs/behaviour/review-window.md, "Overview").
import BifrostReviews
import BifrostSessions
import Foundation

extension ReviewPage {
    package var viewer: String { links.list().account ?? "" }

    package var needs: [MergeNeed] {
        // What it says about the branch isn't true any more once that has been updated.
        guard let head = facts.head?.value, !isFromBeforeUpdate else { return [] }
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
        case .failed: MergeNeed(.failed, said ?? "Checks failed", from, opensChecks: true)
        case .running: MergeNeed(.running, "Checks running", from, opensChecks: true)
        case .passed, nil: nil
        }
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

    package var points: [OverviewPoint] {
        guard let row, let pr, links.list().queue[pr] != nil else { return [] }
        var known = OverviewFacts(row: row)
        known.viewer = viewer
        if let talk = facts.talk?.value {
            known.talks = waitingTalks(talk)
            known.changes = changes(talk)
            known.comment = newestComment(talk)
        }
        if let checks = facts.head?.value?.read.checks {
            known.failed = checks.onHead && !checks.cut ? names(checks) : nil
            let failed = checks.checks.filter(\.isFailed)
            known.optional = Set(failed.filter { $0.need == .notRequired }.map(\.name))
                .subtracting(failed.filter { $0.need != .notRequired }.map(\.name))
        }
        known.fixes = fixes.waiting.map { fix in
            OverviewFacts.Fix(
                id: fix.id, item: fix.id.item ?? CIHold.item, commit: fix.change.commit,
                state: FixText.state(fix, isInDraft: fixes.isInDraft(fix)),
                title: FixText.name(fix.change.message))
        }
        known.held = questions.held.compactMap { card in
            guard let item = card.id.item, let ask = card.ask else { return nil }
            var held = OverviewFacts.Held(
                id: card.id, item: item, isReply: true, state: HeldText.state(card), text: "")
            switch ask {
            case .reply(let reply):
                held.text = "\u{201c}\(OverviewPoints.line(reply))\u{201d}"
            case .ticket(let edit):
                held.isReply = false
                held.text = ProposalTexts.ticketPlace(key: edit.key, field: edit.field)
            case .change, .choices, .question: return nil
            }
            return held
        }
        known.findings = findings.open.map { saved in
            let place: FindingPlace? =
                if case .placed(let place) = findings.spot(saved) { place } else { nil }
            return OverviewFacts.Finding(
                id: saved.id, text: saved.current.body, place: place,
                commit: files.comparison?.bases.head)
        }
        known.hasMerge = merge.waiting != nil
        known.filesLeft = files.leftNow?.whole
        known.commits = files.newCommits
        known.hasStarted = QueueRow.Unsent(links.saved(pr)) != nil
        known.canUpdate = branchOffer == .offered
        known.canAnswer = !questions.open.isEmpty
        known.hasSession = links.openSession(pr) != nil
        known.agent = agentWork?.says
        return OverviewPoints.all(known)
    }

    // Each check once, also when it ran for two reasons.
    private func names(_ checks: HeadChecks) -> [String] {
        var seen: Set<String> = []
        return PRText.sorted(checks.checks).filter(\.isFailed).map(\.name)
            .filter { seen.insert($0).inserted }
    }

    // In your own the ones somebody else spoke last in, and in another's only the ones you're in.
    private func waitingTalks(_ pr: FullPR) -> [OverviewFacts.Talk] {
        let isOwn = row?.isYours == true
        return pr.threads.compactMap { full in
            let said = full.thread.comments
            guard !full.thread.isResolved, let last = said.last, !last.author.isBot,
                !isViewer(last.author.login)
            else { return nil }
            let isAnswer = said.dropLast().contains { isViewer($0.author.login) }
            guard isOwn || isAnswer else { return nil }
            let reply = writing.reply(in: full.thread.id)
            return OverviewFacts.Talk(
                id: full.thread.id, talk: PRText.talk(full), place: Self.place(full),
                commit: pr.headSHA, isDrafted: reply != nil,
                isFinished: reply?.finished == true, isAnswer: isAnswer)
        }.sorted {
            ($0.talk.said.last?.at ?? .distantPast) > ($1.talk.said.last?.at ?? .distantPast)
        }
    }

    // Not the ones you've asked to look again since.
    private func changes(_ pr: FullPR) -> [OverviewFacts.Change] {
        let asked = Set(pr.requested.map { $0.lowercased() })
        return pr.decisions.filter {
            $0.state == .changesRequested && !$0.isBot && !isViewer($0.login)
                && !asked.contains($0.login.lowercased())
        }.map { one in
            let review = pr.reviews.filter {
                $0.author.login == one.login && $0.state == .changesRequested
            }.max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
            let talk = pr.threads.first {
                !$0.thread.isResolved && $0.thread.comments.first?.author.login == one.login
            }
            return OverviewFacts.Change(
                id: review?.id.text ?? one.login, author: one.login, at: review?.submittedAt,
                text: PRText.body(review?.body ?? ""), conversation: talk?.thread.id)
        }
    }

    private func newestComment(_ pr: FullPR) -> PRText.Talk.Said? {
        guard row?.isYours == true else { return nil }
        let yours = pr.comments.filter { isViewer($0.author.login) }.map(\.createdAt).max()
        return pr.comments.filter {
            !$0.author.isBot && !isViewer($0.author.login)
                && $0.createdAt > yours ?? .distantPast
        }.max { $0.createdAt < $1.createdAt }.map(PRText.said)
    }

    private func isViewer(_ login: String) -> Bool { login.lowercased() == viewer.lowercased() }

    // Where a conversation is in the code as it is now.
    static func place(_ full: FullThread) -> FindingPlace? {
        guard !full.isOutdated, let line = full.thread.line else { return nil }
        return FindingPlace(path: full.thread.path, line: line, side: full.side ?? .right)
    }

    // Goes to a conversation in the code. false: it isn't there to see, so Overview shows it.
    package func showInCode(_ conversation: NodeID) -> Bool {
        guard let full = writing.thread(conversation), let place = Self.place(full) else {
            return false
        }
        return showInCode(place, .conversation(conversation))
    }

    // A finding you can get to in the code.
    func isInCode(finding id: String) -> Bool {
        guard let saved = findings.open.first(where: { $0.id == id }),
            case .placed(let place) = findings.spot(saved)
        else { return false }
        return files.row(place.path) != nil
    }

    func showInCode(_ place: FindingPlace, _ card: WritingCardID) -> Bool {
        guard files.row(place.path) != nil else { return false }
        section = .files
        files.go(to: place, takesFocus: true, card: card)
        return true
    }
}
