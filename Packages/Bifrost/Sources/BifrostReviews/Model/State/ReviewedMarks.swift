// The PRs you've reviewed, which Bifrost keeps until you clear them (docs/behaviour/reviews.md,
// "The state"). Each poll's reviewed and closed searches make and refresh the marks, and a review
// you give in Bifrost makes one at once. No poll ever removes a mark, cut or not: only Clear does,
// and a cleared PR comes back only when you review it again, not for new commits, a merge or a
// close.
import BifrostFoundation
import Foundation

// A plain enum is Hashable already, and saying so here lets the panel keep its folded groups in a
// set. The two names keep each mapping in one place: the state name is how state.json writes a
// mark's verdict, as GitHub names a review's state, and the fold name is how ui-state.json writes
// a folded group.
extension ReviewVerdict: Hashable {
    package var stateName: String {
        switch self {
        case .approve: "APPROVED"
        case .requestChanges: "CHANGES_REQUESTED"
        case .comment: "COMMENTED"
        }
    }

    package init?(stateName: String) {
        guard let verdict = Self.all.first(where: { $0.stateName == stateName }) else {
            return nil
        }
        self = verdict
    }

    package var foldName: String {
        switch self {
        case .approve: "approve"
        case .requestChanges: "requestChanges"
        case .comment: "comment"
        }
    }

    package init?(foldName: String) {
        guard let verdict = Self.all.first(where: { $0.foldName == foldName }) else {
            return nil
        }
        self = verdict
    }

    private static let all: [ReviewVerdict] = [.approve, .comment, .requestChanges]
}

// A PR you've reviewed, as Bifrost keeps it. File: an entry of reviewed, with title, author,
// verdict, reviewedAt, updatedAt, newCommits (the count, or -1 when it's unknown, and no key for
// none), dismissed (true, or no key), and closure ("merged" or "closed") and closedAt, which have
// no key while the PR is open.
package struct ReviewedMark: Sendable, Equatable, StoredValue {
    package var title: String, author: String
    package var verdict: ReviewVerdict
    // GitHub's time of your newest review. A review given in Bifrost takes it from the write's
    // answer, and this computer's time only when that answer had none, until a poll shows it.
    package var reviewedAt: Date, updatedAt: Date
    package var since: CommitsSince
    package var closure: PRClosure?, closedAt: Date?
    // Your approval or change request was dismissed (YourReview.isDismissed). The verdict is a
    // comment then, as a Bifrost that doesn't know this field shows it.
    package var isDismissed = false
    package var changes: ChangesWanted?

    package init(
        title: String, author: String, verdict: ReviewVerdict, reviewedAt: Date, updatedAt: Date,
        since: CommitsSince = .none, closure: PRClosure? = nil, closedAt: Date? = nil,
        isDismissed: Bool = false
    ) {
        self.title = title
        self.author = author
        self.verdict = verdict
        self.reviewedAt = reviewedAt
        self.updatedAt = updatedAt
        self.since = since
        self.closure = closure
        self.closedAt = closedAt
        self.isDismissed = isDismissed
    }

    // A mark with a field missing or in a form Bifrost can't read goes whole, so the map drops
    // just that entry and the log names "reviewed".
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "reviewed"),
            let title = object["title"]?.string, let author = object["author"]?.string,
            let verdict = object["verdict"]?.string.flatMap(ReviewVerdict.init(stateName:)),
            let reviewedAt = object["reviewedAt"]?.time, let updatedAt = object["updatedAt"]?.time
        else { return nil }
        var since = CommitsSince.none
        if let value = object["newCommits"] {
            switch value.wholeNumber {
            case .some(-1): since = .unknown
            case let count? where count > 0: since = .count(count)
            default: return nil
            }
        }
        var closure: PRClosure?
        if let value = object["closure"] {
            guard let read = value.string.flatMap(PRClosure.init(rawValue:)) else { return nil }
            closure = read
        }
        var closedAt: Date?
        if let value = object["closedAt"] {
            guard let read = value.time else { return nil }
            closedAt = read
        }
        self.init(
            title: title, author: author, verdict: verdict, reviewedAt: reviewedAt,
            updatedAt: updatedAt, since: since, closure: closure, closedAt: closedAt,
            isDismissed: object["dismissed"] == .bool(true))
        if let by = object["changesBy"]?.string, let at = object["changesAt"]?.time {
            changes = ChangesWanted(by: by, at: at)
        }
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "title": .string(title), "author": .string(author),
            "verdict": .string(verdict.stateName), "reviewedAt": .time(reviewedAt),
            "updatedAt": .time(updatedAt),
        ]
        switch since {
        case .count(let count) where count > 0: fields["newCommits"] = .int(count)
        case .unknown: fields["newCommits"] = .int(-1)
        case .none, .count: break
        }
        if let closure { fields["closure"] = .string(closure.rawValue) }
        if let closedAt { fields["closedAt"] = .time(closedAt) }
        if isDismissed { fields["dismissed"] = .bool(true) }
        if let changes {
            (fields["changesBy"], fields["changesAt"]) = (.string(changes.by), .time(changes.at))
        }
        return .object(fields)
    }

    // What every poll that lists the PR brings up to date, whatever it says about your review. A
    // PR in the open search has no closure, so a reopened PR loses its own.
    fileprivate mutating func refresh(_ pr: ReviewedPR) {
        title = pr.title
        author = pr.author
        updatedAt = pr.updatedAt
        closure = pr.closure
        closedAt = pr.closedAt
        changes = pr.changes
    }
}

extension ReviewsState {
    // Record what a poll's reviewed and closed searches say. While the reviewed search is
    // missing or unreadable this does nothing, and the first poll that has it is the first run,
    // which sets reviewedFrom. For each PR with a review of yours:
    // - A PR cleared at or after your review stays cleared, so only a newer review brings it
    //   back, and that review drops its cleared entry.
    // - A closed PR with no mark that closed before the first run never shows, so the first run
    //   takes the open PRs and not every PR you've ever reviewed.
    // - Otherwise its mark is made or refreshed. A mark takes the poll's verdict, time and
    //   commits since only when the poll's review isn't older, or has the same verdict: a poll
    //   that started before a review you gave in Bifrost can still show the one before it, and
    //   that never turns the verdict back. The same verdict is the review Bifrost wrote, so the
    //   mark takes GitHub's time for it, which is a moment before this computer's, and from then
    //   on counts the new commits.
    // - While nobody knows yet whether the poll's review is one that counts (isUnsure), the mark or
    //   the clear that's there stays. A PR with neither shows at once.
    // A PR with no review of yours in the lists (only a pending one, or more than
    // latestReviewsLimit reviewers) makes no mark, and only refreshes one that's there.
    package mutating func recordReviewed(_ answer: PollAnswer, now: Date) {
        guard !answer.faults.contains(.reviewed) else { return }
        let from = reviewedFrom ?? now
        reviewedFrom = from
        for pr in answer.reviewed + answer.closed {
            record(pr, from: from)
        }
        reviewed = Self.keepNewest(reviewed, Self.maxReviewed, \.reviewedAt)
    }

    // Clear the marks from Bifrost. Nothing changes on GitHub. The clear keeps the later of now
    // and the review's time, so a clock behind GitHub's never lets the same review bring the PR
    // back.
    package mutating func clearReviewed(_ keys: [PRKey], now: Date) {
        for key in keys {
            guard let mark = reviewed.removeValue(forKey: key) else { continue }
            cleared[key] = max(now, mark.reviewedAt)
        }
        cleared = Self.keepNewest(cleared, Self.maxCleared) { $0 }
    }

    // A review you gave in Bifrost, once GitHub confirmed it, makes or replaces the PR's mark at
    // once, as the reviewed search can take a while to list it. pr is the For review PR the review
    // went on. It's a review of the head, so there are no commits since, and it brings a cleared
    // PR back. The verdict is the one the poll will read (YourReview): a comment keeps your
    // earlier approval or change request, which the For review PR still has as your opinion, so
    // the mark doesn't stick on You commented once the poll lists the same review as an approval.
    // The mark takes GitHub's time for the review, so a clear right after it holds against the
    // poll that lists it even when this computer's clock is behind GitHub's, and now only when
    // GitHub didn't give one.
    package mutating func noteReview(_ pr: PullRequest, _ review: ConfirmedReview, now: Date) {
        let before = review.verdict == .comment ? YourReview(pr.viewerReviews) : nil
        let verdict = before?.verdict ?? review.verdict
        reviewed[pr.key] = ReviewedMark(
            title: pr.title, author: pr.author, verdict: verdict, reviewedAt: review.at ?? now,
            updatedAt: pr.updatedAt, isDismissed: before?.isDismissed ?? false)
        cleared[pr.key] = nil
        reviewed = Self.keepNewest(reviewed, Self.maxReviewed, \.reviewedAt)
    }

    // One PR of the reviewed or closed search, with the time of the first run.
    private mutating func record(_ pr: ReviewedPR, from: Date) {
        let known = reviewed[pr.key]
        let keeps = pr.isUnsure && (known != nil || cleared[pr.key] != nil)
        guard let yours = pr.yours, !keeps else {
            if var mark = known {
                mark.refresh(pr)
                reviewed[pr.key] = mark
            }
            return
        }
        if let at = cleared[pr.key], at >= yours.at { return }
        if known == nil, pr.closure != nil, (pr.closedAt ?? pr.updatedAt) < from { return }
        var mark =
            known
            ?? ReviewedMark(
                title: pr.title, author: pr.author, verdict: yours.verdict,
                reviewedAt: yours.at, updatedAt: pr.updatedAt, since: pr.since,
                isDismissed: yours.isDismissed)
        if yours.at >= mark.reviewedAt || yours.verdict == mark.verdict {
            mark.verdict = yours.verdict
            mark.reviewedAt = yours.at
            mark.since = pr.since
            mark.isDismissed = yours.isDismissed
        }
        mark.refresh(pr)
        reviewed[pr.key] = mark
        cleared[pr.key] = nil
    }

    // The newest limit entries of a map by their times, with ties kept by the text of the key,
    // so the same map always keeps the same entries.
    static func keepNewest<Value>(
        _ map: [PRKey: Value], _ limit: Int, _ time: (Value) -> Date
    ) -> [PRKey: Value] {
        guard map.count > limit else { return map }
        let kept = map.sorted { (time($0.value), $0.key.text) > (time($1.value), $1.key.text) }
        return Dictionary(uniqueKeysWithValues: kept.prefix(limit).map { ($0.key, $0.value) })
    }
}
