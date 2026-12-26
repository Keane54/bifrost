// What a good poll leaves in the Reviews state (docs/behaviour/reviews.md, "What each poll
// records"), and the Remove of a row. The watcher calls recordPoll in the same store update for
// each poll, before it builds the rows, so the first poll never flashes an open request. After
// the rows, it calls recordNotices for the notifications of the new requests.
import BifrostFoundation
import Foundation

extension ReviewsState {
    // Record what a good poll says about the requests, and give the requests that arrived with
    // it (ReviewRows.isNewRequest). The rules:
    // - The first poll after the first turn-on records the turn-on: its time, each open request
    //   as a request that does not flash, the open items of the PRs of the user, and the start of
    //   new request work (fixFrom) when the state has none.
    // - The first poll for another account of gh is a turn-on too: what's there already doesn't
    //   flash or start work, and Reviewed and Closed begin again. What Bifrost knows about a
    //   request stays, as the account can be back in a moment.
    // - A PR that's in the lists under another name, as after a rename of its repository, takes its
    //   record along (follow).
    // - A request that came after the turn-on is new. A request from before the turn-on that
    //   shows only later (GitHub gives the first 50) is not.
    // - A direct request that came again after its first sight is new again: it loses its pause,
    //   and Claude's mark and the error of the last round go. A team request keeps its pause.
    // - A request that is not in the answer goes, with its pause and its remove, so it is new
    //   when it comes back. It goes at once when the answer says that the PR closed or that you've
    //   reviewed it since. With no reason it can still be open, as the search can leave one out
    //   and gh can be on another account for a moment, so it goes after WorkRule.leftOutLimit.
    //   While the answer is cut or has errors, it keeps its entry, its pause and its remove.
    // - A removed PR shows again after a new request for the review.
    // - A pause that ended goes.
    // - Each question about a PR of the user takes what GitHub says about its conversation
    //   (PRState.hear), before the rows count the questions, and the reason of a failed round goes
    //   once everything it was about is finished (reasonIsOver).
    // The first sight of a request is never before its request time, so a late clock of this
    // computer never makes a request new at each poll.
    @discardableResult
    package mutating func recordPoll(_ answer: PollAnswer, now: Date) -> Set<PRKey> {
        for pr in answer.mine + answer.toReview { follow(pr, now: now) }
        let isOther = account.map { $0.lowercased() != answer.viewer.lowercased() } ?? false
        let first = turnedOnAt == nil
        account = answer.viewer
        if isOther {
            turnedOnAt = now
            reviewed = [:]
        }
        var marks: [PRKey: RequestMark] = [:]
        var arrived: Set<PRKey> = []
        for pr in answer.toReview {
            let known = requests[pr.key]
            let seen = max(now, pr.requestedAt)
            if first || (isOther && known == nil) {
                marks[pr.key] = RequestMark(firstSeen: known?.firstSeen ?? seen, baseline: true)
            } else if ReviewRows.isNewRequest(pr, self) {
                marks[pr.key] = RequestMark(firstSeen: seen, baseline: false)
                arrived.insert(pr.key)
                if known != nil {
                    prs[pr.key]?.recommendation = nil
                    prs[pr.key]?.lastError = nil
                }
            } else {
                marks[pr.key] = known ?? RequestMark(firstSeen: seen, baseline: true)
                marks[pr.key]?.missingSince = nil
            }
        }
        // A draft isn't asking for anything yet, so it's a new request from when it's ready.
        for pr in answer.toReview where pr.isDraft && pr.isDirectRequest {
            marks[pr.key]?.baseline = false
            marks[pr.key]?.waitAsDraft()
        }
        if answer.toReviewCut || !answer.errors.isEmpty {
            marks.merge(requests) { mark, _ in mark }
        } else {
            for (key, mark) in requests where marks[key] == nil && !answer.ends(mark, of: key) {
                let since = mark.missingSince ?? now
                let away = Duration.seconds(now.timeIntervalSince(since))
                guard away < WorkRule.leftOutLimit else { continue }
                marks[key] = mark
                marks[key]?.missingSince = since
            }
        }
        pauses = pauses.filter { key, until in
            until > now && marks[key] != nil && !arrived.contains(key)
        }
        hidden = hidden.filter { key, at in
            guard let pr = answer.toReview.first(where: { $0.key == key }) else {
                return marks[key] != nil
            }
            return pr.requestedAt <= at
        }
        requests = marks
        if first {
            turnedOnAt = now
            baseline = Self.openItems(answer)
            // New request work starts at the first turn-on, as it does after a take-over.
            fixFrom = fixFrom ?? now
        } else if isOther {
            baseline = Self.openItems(answer)
            fixFrom = now
        }
        for pr in answer.mine {
            prs[pr.key]?.hear(pr.threads)
            if reasonIsOver(pr, viewer: answer.viewer) { prs[pr.key]?.lastError = nil }
        }
        return arrived
    }

    // Keep the ID that GitHub gave the PR with its record. When a PR that Bifrost has no record of
    // has the ID of another one, that's the same PR after its repository was renamed or moved, so
    // it takes the record over and nothing is answered twice. The copy and the sessions stay under
    // the old name and go as they do for any PR that has left the lists, and what never went to
    // GitHub waits as after Don't send the rest. A round that still runs ends first.
    private mutating func follow(_ pr: PullRequest, now: Date) {
        guard let id = pr.id else { return }
        if prs[pr.key] == nil,
            let (old, record) = prs.first(where: { $0.value.id == id && $0.value.round == nil })
        {
            var left = PRState()
            left.requestSession = record.requestSession
            left.reviewSession = record.reviewSession
            prs[old] = left == PRState() ? nil : left
            var moved = record
            if let outbox = record.outbox { moved.dropOutbox(now: now, hold: !outbox.applying) }
            moved.clearCopy()
            moved.reviewSession = nil
            prs[pr.key] = moved
        }
        if let known = prs[pr.key], known.id != id { prs[pr.key]?.id = id }
    }

    // True when nothing is left that the reason on a PR of the user could be about: no round runs,
    // no write waits, no question waits for the user or a round, and GitHub says that the
    // conversation of each held item is resolved. A held item that the answer doesn't list, or that
    // has no conversation, keeps the reason. With no held item to go by, the answer has to be whole
    // and show no open item.
    private func reasonIsOver(_ pr: PullRequest, viewer: String) -> Bool {
        guard let prState = prs[pr.key], prState.lastError != nil, prState.round == nil,
            prState.outbox == nil, prState.questions.values.allSatisfy(\.isQuiet)
        else { return false }
        if !prState.held.isEmpty {
            let resolved = Set(pr.threads.filter { $0.resolved == true }.map(\.id))
            return prState.held.allSatisfy {
                resolved.contains($0) || prState.questions[$0]?.isQuiet == true
            }
        }
        guard !pr.truncatedThreads, !pr.truncatedReviews, !pr.truncatedComments else {
            return false
        }
        let open = OpenItems(
            threads: pr.threads, reviews: pr.reviews, comments: pr.comments, viewer: viewer,
            state: prState, baseline: Set(baseline), since: fixFrom ?? turnedOnAt,
            posted: Set(posted.map(\.id)))
        return open.work.isEmpty && open.older.isEmpty && open.laterCopilot.isEmpty
    }

    // Record which new requests notify after a good poll, and give them in the order of the rows.
    // rows are the For review rows of the poll, and arrived holds the requests that came with it
    // (recordPoll). A new request notifies one time, at the first poll where its row flashes. The
    // rules:
    // - A request that came while a failed check stops a review does not flash (ReviewRow.flash).
    //   Its notice waits (RequestMark.noticeWaitsForCI) until a poll where its row flashes.
    // - 2.0.0 also let a notice wait for an optional check. One of those stays quiet while that's
    //   all that fails, so an update doesn't notify of every old request at once. When GitHub says
    //   that a required check fails, it's a wait like any other.
    // - A draft's notice waits the same way until it's ready for review, also when the user has
    //   looked at it or when it was there before the first turn-on.
    // - Checks that GitHub couldn't give say nothing, so a notice that waits goes on waiting. A
    //   request that just came notifies all the same, as they may never be there to read.
    // - A waiting notice goes with no notification when the row is not a new request any more:
    //   the user reviewed the PR, acted on it in Bifrost or paused it, or others approved it.
    // - A PR with no row keeps its waiting notice, because a cut answer can miss an open request.
    //   A request that went loses its mark in recordPoll, and the notice with it.
    // - A request that comes again gets a new mark, so it notifies again, as before.
    package mutating func recordNotices(_ rows: [ReviewRow], arrived: Set<PRKey>) -> [PRKey] {
        var due: [PRKey] = []
        for row in rows {
            guard let mark = requests[row.id], arrived.contains(row.id) || mark.noticeWaitsForCI
            else { continue }
            if row.isDraft { continue }
            if mark.noticeWaitsForCI, !mark.knowsOptional, row.state == .toReview(.newRequest),
                row.ci == .failing, row.failsOnlyOptional != false
            {
                continue
            }
            if mark.noticeWaitsForCI, !mark.waitsAsDraft, row.hasUnreadChecks,
                row.state == .toReview(.newRequest)
            {
                continue
            }
            let isNew =
                row.state == .toReview(.newRequest) || (mark.waitsAsDraft && row.isStillOpen)
            if isNew, !row.isStoppedByChecks { due.append(row.id) }
            if isNew, row.isStoppedByChecks {
                requests[row.id]?.wait()
            } else {
                requests[row.id]?.endWait()
            }
        }
        return due
    }

    // Remove the For review row of the PR in Bifrost: it shows nowhere until a new request for the
    // review. Nothing changes on GitHub. A request time after the clock of this computer is the
    // time of the remove, so the same request never shows the PR again.
    package mutating func hide(_ pr: PullRequest, now: Date) {
        hidden[pr.key] = max(now, pr.requestedAt)
    }

    // The open items of the PRs of the user at the first turn-on: they wait for Address comments.
    private static func openItems(_ answer: PollAnswer) -> [NodeID] {
        var seen: Set<NodeID> = []
        var items: [NodeID] = []
        for pr in answer.mine {
            let open = OpenItems(
                threads: pr.threads, reviews: pr.reviews, comments: pr.comments,
                viewer: answer.viewer, state: PRState(), baseline: [], since: nil,
                reviewsCut: pr.truncatedReviews)
            for item in open.work + open.older where seen.insert(item.id).inserted {
                items.append(item.id)
            }
        }
        return items
    }
}

extension PollAnswer {
    // True when the answer says why a request isn't in it: the PR closed, or you've reviewed it
    // since the request.
    fileprivate func ends(_ mark: RequestMark, of pr: PRKey) -> Bool {
        if closed.contains(where: { $0.key == pr }) { return true }
        let yours = reviewed.first { $0.key == pr }?.yours
        return yours.map { $0.at >= mark.firstSeen } ?? false
    }
}
