import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The marks of the PRs you've reviewed (ReviewedMarks.swift), with Fixtures/poll-reviewed.json:
// 301 to 306 are open and reviewed, 308 closed on 2026-12-06 and 307 merged on 2026-12-05. The
// tests use fixed times after the fixture's, as the row tests use Rows.now.

private typealias R = Rows

private func time(_ text: String) throws -> Date {
    try Date(text, strategy: .iso8601)
}

// The time of the first run, 2026-12-07 12:00 UTC, a day after the fixture's newest update.
private let now = Date(timeIntervalSince1970: 1_796_644_800)

private func later(_ hours: Double) -> Date {
    now.addingTimeInterval(hours * 3600)
}

private func fixture() throws -> PollAnswer {
    try PollAnswer.decode(FixtureFiles.data("poll-reviewed")).get()
}

private func pr(_ list: [ReviewedPR], _ number: Int) throws -> ReviewedPR {
    try #require(list.first { $0.key.number == number })
}

private func key(_ number: Int) throws -> PRKey {
    try R.key("owner-a/repo-d#\(number)")
}

private func numbers<Value>(_ map: [PRKey: Value]) -> [Int] {
    map.keys.map(\.number).sorted()
}

// A whole answer that lists no PR you've reviewed.
private func noPRs() -> PollAnswer {
    PollAnswer(viewer: R.viewer)
}

private func stored(_ data: Data) throws -> StoredReviewsState {
    try JSONDecoder().decode(StoredReviewsState.self, from: data)
}

private func saved(_ state: ReviewsState) throws -> [String: JSONValue] {
    try #require(try JSONDecoder().decode(JSONValue.self, from: JSONFile.encode(state)).object)
}

// A file of version 1 with these fields.
private func file(_ fields: [String: Any]) throws -> Data {
    var root = fields
    root["version"] = 1
    return try JSONSerialization.data(withJSONObject: root)
}

private func milliseconds(_ date: Date) -> Int {
    Int((date.timeIntervalSince1970 * 1000).rounded())
}

private func mark(_ number: Int, at reviewedAt: Date) -> ReviewedMark {
    ReviewedMark(
        title: "Change \(number)", author: "author-b", verdict: .approve, reviewedAt: reviewedAt,
        updatedAt: reviewedAt)
}

@Suite("the marks of the reviewed PRs", .testTimeLimit)
struct ReviewedMarksTests {
    @Test func theFirstRunTakesTheOpenPRsAndNoOlderCloses() throws {
        let answer = try fixture()
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        expectEqual(state.reviewedFrom, now)
        // 307 and 308 closed before the first run. 306 is also in For review, which the rows
        // sort out.
        expectEqual(numbers(state.reviewed), [301, 302, 303, 304, 305, 306])
        #expect(state.cleared.isEmpty)
        let first = ReviewedMark(
            title: "Add a retry to the upload", author: "author-b", verdict: .approve,
            reviewedAt: try time("2026-12-01T10:00:00Z"),
            updatedAt: try time("2026-12-06T08:00:00Z"), since: .count(2))
        try expectEqual(state.reviewed[key(301)], first)
        try expectEqual(state.reviewed[key(306)]?.verdict, .requestChanges)
        try expectEqual(state.reviewed[key(304)]?.verdict, .approve)
        try expectEqual(state.reviewed[key(303)]?.verdict, .comment)
        try expectEqual(state.reviewed[key(305)]?.since, .count(1))
        try expectEqual(state.reviewed[key(302)]?.since, .unknown)

        // A later poll doesn't move the first run.
        let before = state
        state.recordReviewed(answer, now: later(1))
        expectEqual(state, before)
    }

    @Test func aPRThatClosesAfterTheFirstRunGetsItsClosure() throws {
        let answer = try fixture()
        let closed = try pr(answer.closed, 308)
        var open = closed
        open.closure = nil
        open.closedAt = nil
        open.updatedAt = try time("2026-12-05T18:00:00Z")
        // The first run sits between 307's merge and 308's close, and sees 308 open.
        let firstRun = try time("2026-12-05T20:00:00Z")
        var state = ReviewsState()
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [open]), now: firstRun)
        #expect(try state.reviewed[key(308)]?.closure == nil)

        state.recordReviewed(answer, now: now)
        let mark = try #require(state.reviewed[key(308)])
        #expect(try mark.closure == .closed && mark.closedAt == time("2026-12-06T10:00:00Z"))
        try expectEqual(mark.updatedAt, time("2026-12-06T10:00:00Z"))
        #expect(mark.verdict == .comment && mark.since == .count(1))
        expectEqual(state.reviewedFrom, firstRun)
        // 307 merged before the first run, so it never shows.
        #expect(try state.reviewed[key(307)] == nil)

        // A PR the first run didn't list (an open search has the newest 50) shows when it
        // closes after the first run, too.
        var unseen = ReviewsState()
        unseen.recordReviewed(noPRs(), now: firstRun)
        unseen.recordReviewed(PollAnswer(viewer: R.viewer, closed: answer.closed), now: now)
        expectEqual(numbers(unseen.reviewed), [308])
        try expectEqual(unseen.reviewed[key(308)]?.closure, .closed)
    }

    @Test func aPRClosedBeforeTheFirstRunNeverShows() throws {
        let answer = try fixture()
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        state.recordReviewed(answer, now: later(1))
        #expect(try state.reviewed[key(307)] == nil && state.reviewed[key(308)] == nil)
        // Not even after a new review of yours on it.
        var merged = try pr(answer.closed, 307)
        merged.yours?.at = later(2)
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [merged]), now: later(3))
        #expect(try state.reviewed[key(307)] == nil)
        // A merge with no close time goes by its update time.
        var timeless = merged
        timeless.closedAt = nil
        timeless.updatedAt = later(2)
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [timeless]), now: later(3))
        try expectEqual(state.reviewed[key(307)]?.closure, .merged)
    }

    @Test func aReopenedPRLosesItsClosure() throws {
        let answer = try fixture()
        var closed = try pr(answer.closed, 308)
        closed.closedAt = later(1)
        var state = ReviewsState()
        state.recordReviewed(noPRs(), now: now)
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [closed]), now: later(1))
        try expectEqual(state.reviewed[key(308)]?.closure, .closed)

        var reopened = closed
        reopened.closure = nil
        reopened.closedAt = nil
        reopened.updatedAt = later(2)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [reopened]), now: later(2))
        let mark = try #require(state.reviewed[key(308)])
        #expect(mark.closure == nil && mark.closedAt == nil && mark.updatedAt == later(2))
    }

    @Test func aMissingReviewedSearchStartsNoFirstRunAndKeepsTheMarks() throws {
        let answer = try fixture()
        var missing = answer
        missing.reviewed = []
        missing.reviewedCut = true
        missing.faults = [.reviewed]
        var state = ReviewsState()
        state.recordReviewed(missing, now: now)
        expectEqual(state, ReviewsState())

        // With marks, nothing changes either, not even from the closed search.
        state.recordReviewed(answer, now: now)
        let before = state
        var newer = try pr(answer.reviewed, 301)
        newer.closure = .merged
        newer.closedAt = later(1)
        newer.yours?.at = later(1)
        missing.closed = [newer]
        state.recordReviewed(missing, now: later(2))
        expectEqual(state, before)
        // A missing closed search alone still lets the reviewed one count.
        var noClosed = answer
        noClosed.closed = []
        noClosed.faults = [.closed]
        var fresh = ReviewsState()
        fresh.recordReviewed(noClosed, now: now)
        #expect(fresh.reviewedFrom == now && fresh.reviewed.count == 6)
    }

    @Test func aCutAnswerNeverDropsAMark() throws {
        let answer = try fixture()
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        let before = state
        let cut = try PollAnswer(
            viewer: R.viewer, reviewed: [pr(answer.reviewed, 301)], closed: [],
            reviewedCut: true, closedCut: true)
        state.recordReviewed(cut, now: later(1))
        expectEqual(state, before)
        // A whole answer that lists none of them drops none either.
        state.recordReviewed(noPRs(), now: later(2))
        expectEqual(state, before)
    }

    @Test func aPRWithNoReviewOfYoursOnlyRefreshesItsMark() throws {
        let answer = try fixture()
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        // GitHub lists more than 20 reviewers, so the lists don't hold yours any more.
        var busy = try pr(answer.reviewed, 301)
        busy.yours = nil
        busy.since = .none
        busy.title = "Add a retry to the upload, with backoff"
        busy.updatedAt = later(1)
        var unknown = try pr(answer.reviewed, 303)
        unknown.key = try key(399)
        unknown.yours = nil
        let lacking = PollAnswer(viewer: R.viewer, reviewed: [busy, unknown])
        state.recordReviewed(lacking, now: later(1))
        let mark = try #require(state.reviewed[key(301)])
        expectEqual(mark.title, "Add a retry to the upload, with backoff")
        expectEqual(mark.updatedAt, later(1))
        #expect(mark.verdict == .approve && mark.since == .count(2))
        try expectEqual(mark.reviewedAt, time("2026-12-01T10:00:00Z"))
        // A PR with no review of yours and no mark makes none.
        #expect(try state.reviewed[key(399)] == nil)
    }

    @Test func aClearedPRComesBackOnlyWithANewerReview() throws {
        let answer = try fixture()
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        try state.clearReviewed([key(301), key(399)], now: later(1))
        #expect(try state.reviewed[key(301)] == nil && state.reviewed.count == 5)
        try expectEqual(state.cleared, [key(301): later(1)])

        // New commits, a merge or the same review again don't bring it back.
        var pushed = try pr(answer.reviewed, 301)
        pushed.since = .count(5)
        pushed.updatedAt = later(2)
        var merged = pushed
        merged.closure = .merged
        merged.closedAt = later(3)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [pushed]), now: later(2))
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [merged]), now: later(3))
        #expect(try state.reviewed[key(301)] == nil)
        // A review at the very time of the clear doesn't either.
        var same = merged
        same.yours?.at = later(1)
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [same]), now: later(3))
        #expect(try state.reviewed[key(301)] == nil)

        // A newer review does, with its closure, and its cleared entry goes.
        var again = merged
        again.yours = YourReview(verdict: .comment, at: later(4), commit: nil)
        again.since = .none
        state.recordReviewed(PollAnswer(viewer: R.viewer, closed: [again]), now: later(4))
        let back = try #require(state.reviewed[key(301)])
        #expect(back.verdict == .comment && back.reviewedAt == later(4))
        #expect(back.closure == .merged && state.cleared.isEmpty)

        // The clear keeps the review's time when this computer's clock is behind GitHub's.
        try state.clearReviewed([key(301)], now: later(3))
        try expectEqual(state.cleared[key(301)], later(4))
    }

    @Test func aReviewGivenHereMakesAMarkAtOnce() throws {
        let pull = try R.pull(
            "owner-a/repo-d#309", title: "Add a dark theme", author: "author-c",
            updatedAt: time("2026-12-07T11:00:00Z"))
        var state = ReviewsState()
        state.cleared[pull.key] = try time("2026-12-07T10:00:00Z")
        state.noteReview(pull, ConfirmedReview(.requestChanges, head: R.head), now: now)
        let made = ReviewedMark(
            title: "Add a dark theme", author: "author-c", verdict: .requestChanges,
            reviewedAt: now, updatedAt: try time("2026-12-07T11:00:00Z"))
        expectEqual(state.reviewed, [pull.key: made])
        #expect(state.cleared.isEmpty && state.reviewedFrom == nil)

        // A second review replaces the mark, and a review is of the head, so nothing's new since.
        state.reviewed[pull.key]?.since = .count(3)
        state.noteReview(pull, ConfirmedReview(.approve, head: R.head), now: later(1))
        expectEqual(state.reviewed[pull.key]?.verdict, .approve)
        expectEqual(state.reviewed[pull.key]?.reviewedAt, later(1))
        expectEqual(state.reviewed[pull.key]?.since, CommitsSince.none)
    }

    // R9 (b): a poll that started before the review given here still shows the older comment,
    // and it never turns the approval back. A poll with the approval itself, at GitHub's time a
    // moment before this computer's, takes that time and from then on counts new commits.
    @Test func anOlderPollNeverTurnsBackAReviewGivenHere() throws {
        let answer = try fixture()
        let pull = try R.pull("owner-a/repo-d#303", title: "Tidy the log lines")
        var state = ReviewsState()
        state.recordReviewed(answer, now: now)
        state.noteReview(pull, ConfirmedReview(.approve, head: R.head), now: later(1))

        var stale = try pr(answer.reviewed, 303)
        stale.since = .count(1)
        stale.title = "Tidy the log lines and the levels"
        stale.updatedAt = later(0.5)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [stale]), now: later(1.1))
        let kept = try #require(state.reviewed[key(303)])
        #expect(kept.verdict == .approve && kept.reviewedAt == later(1))
        expectEqual(kept.since, CommitsSince.none)
        expectEqual(kept.title, "Tidy the log lines and the levels")
        expectEqual(kept.updatedAt, later(0.5))

        var caughtUp = stale
        caughtUp.yours = YourReview(verdict: .approve, at: later(0.999), commit: R.head)
        caughtUp.since = .count(2)
        caughtUp.updatedAt = later(3)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [caughtUp]), now: later(3))
        let counted = try #require(state.reviewed[key(303)])
        #expect(counted.verdict == .approve && counted.reviewedAt == later(0.999))
        expectEqual(counted.since, .count(2))
    }

    // A comment given here keeps your earlier approval or change request, which the For review PR
    // has as your opinion, because that's what the poll will read. So the poll that lists the
    // comment as your approval takes GitHub's time and counts the commits since, instead of
    // leaving the mark on You commented. With no earlier opinion, or a dismissed one, it's a
    // comment, and a review that isn't a comment is its own verdict.
    @Test func aCommentGivenHereKeepsYourEarlierVerdict() throws {
        func opinion(_ state: ReviewState) -> ViewerOpinion {
            ViewerOpinion(state: state, commit: R.head, submittedAt: later(-24))
        }
        let comment = ConfirmedReview(.comment, head: R.head)
        var state = ReviewsState()
        let cases: [(earlier: ReviewState?, verdict: ReviewVerdict)] = [
            (.approved, .approve), (.changesRequested, .requestChanges), (.dismissed, .comment),
            (nil, .comment),
        ]
        for (earlier, verdict) in cases {
            let pull = try R.pull(
                "owner-a/repo-d#309", viewerReviews: earlier.map { [opinion($0)] } ?? [])
            state.noteReview(pull, comment, now: now)
            expectEqual(state.reviewed[pull.key]?.verdict, verdict)
        }
        let approved = try R.pull("owner-a/repo-d#309", viewerReviews: [opinion(.approved)])
        state.noteReview(approved, ConfirmedReview(.requestChanges, head: R.head), now: now)
        expectEqual(state.reviewed[approved.key]?.verdict, .requestChanges)

        state.noteReview(approved, comment, now: later(1))
        let listed = ReviewedPR(
            key: approved.key, title: approved.title, author: approved.author,
            updatedAt: later(2), closure: nil, closedAt: nil,
            yours: YourReview(verdict: .approve, at: later(0.999), commit: R.head),
            since: .count(1))
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [listed]), now: later(2))
        let mark = try #require(state.reviewed[approved.key])
        #expect(mark.verdict == .approve && mark.reviewedAt == later(0.999))
        expectEqual(mark.since, .count(1))
    }

    // A clear right after a review given here keeps the later of now and the review's time, as
    // the For review Remove does. With this computer's clock five seconds behind GitHub's, the poll
    // that lists the review has moved the mark to GitHub's time, so the clear takes that time and
    // the same review never brings the PR back. A clear before any poll lists the review holds
    // against a review up to the time of the clear.
    @Test func aClearRightAfterAReviewGivenHereHolds() throws {
        let pull = try R.pull("owner-a/repo-d#309", title: "Add a dark theme")
        let approval = ConfirmedReview(.approve, head: R.head)
        func seconds(_ hours: Double, _ offset: Double) -> Date {
            later(hours).addingTimeInterval(offset)
        }
        var state = ReviewsState()
        state.recordReviewed(noPRs(), now: now)
        state.noteReview(pull, approval, now: later(1))
        let github = seconds(1, 5)
        let listed = ReviewedPR(
            key: pull.key, title: pull.title, author: pull.author, updatedAt: github,
            closure: nil, closedAt: nil,
            yours: YourReview(verdict: .approve, at: github, commit: R.head), since: .none)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [listed]), now: seconds(1, 2))
        expectEqual(state.reviewed[pull.key]?.reviewedAt, github)
        state.clearReviewed([pull.key], now: seconds(1, 3))
        expectEqual(state.cleared[pull.key], github)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [listed]), now: seconds(1, 4))
        #expect(state.reviewed[pull.key] == nil)

        state.noteReview(pull, approval, now: later(2))
        state.clearReviewed([pull.key], now: seconds(2, 3))
        expectEqual(state.cleared[pull.key], seconds(2, 3))
        var same = listed
        same.yours?.at = seconds(2, 3)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [same]), now: seconds(2, 4))
        #expect(state.reviewed[pull.key] == nil)
    }

    // The state after a first run that found nothing holds only reviewedFrom, which is the one
    // new key it writes, and it reads back the same.
    @Test func aStateWithOnlyTheFirstRunRoundTrips() throws {
        var state = ReviewsState()
        state.reviewedFrom = now
        let fields = try saved(state)
        expectEqual(fields["reviewedFrom"], .int(milliseconds(now)))
        #expect(fields["reviewed"] == nil && fields["cleared"] == nil)
        let read = try stored(JSONFile.encode(state))
        #expect(read.dropped == [] && read.state == state)
    }

    @Test func theMarksRoundTripAndAnOldFileGainsNoKeys() throws {
        let merged = ReviewedMark(
            title: "Drop the old importer", author: "author-d", verdict: .approve,
            reviewedAt: try time("2026-12-05T15:00:00Z"),
            updatedAt: try time("2026-12-05T16:00:00Z"), closure: .merged,
            closedAt: try time("2026-12-05T16:00:00Z"))
        var state = ReviewsState()
        state.reviewedFrom = now
        state.reviewed = try [
            key(301): ReviewedMark(
                title: "Add a retry to the upload", author: "author-b", verdict: .comment,
                reviewedAt: try time("2026-12-01T10:00:00Z"),
                updatedAt: try time("2026-12-06T08:00:00Z"), since: .count(2)),
            key(302): ReviewedMark(
                title: "Split the settings page", author: "author-c", verdict: .requestChanges,
                reviewedAt: try time("2026-12-01T09:00:00Z"),
                updatedAt: try time("2026-12-02T09:30:00Z"), since: .unknown, closure: .closed,
                closedAt: try time("2026-12-06T10:00:00Z")),
            key(307): merged,
        ]
        state.cleared = try [key(308): later(1)]
        let read = try stored(JSONFile.encode(state))
        #expect(read.dropped == [] && read.state == state)

        let fields = try saved(state)
        expectEqual(fields["reviewedFrom"], .int(milliseconds(now)))
        expectEqual(fields["cleared"], ["owner-a/repo-d#308": .int(milliseconds(later(1)))])
        let reviewed = try #require(fields["reviewed"]?.object)
        let mergedAt = JSONValue.int(milliseconds(try time("2026-12-05T16:00:00Z")))
        let expected: JSONValue = [
            "title": "Drop the old importer", "author": "author-d", "verdict": "APPROVED",
            "reviewedAt": .int(milliseconds(try time("2026-12-05T15:00:00Z"))),
            "updatedAt": mergedAt, "closure": "merged", "closedAt": mergedAt,
        ]
        expectEqual(reviewed["owner-a/repo-d#307"], expected)
        expectEqual(reviewed["owner-a/repo-d#301"]?.object?["verdict"], "COMMENTED")
        expectEqual(reviewed["owner-a/repo-d#301"]?.object?["newCommits"], 2)
        #expect(reviewed["owner-a/repo-d#301"]?.object?["closure"] == nil)
        expectEqual(reviewed["owner-a/repo-d#302"]?.object?["verdict"], "CHANGES_REQUESTED")
        expectEqual(reviewed["owner-a/repo-d#302"]?.object?["newCommits"], -1)
        #expect(reviewed["owner-a/repo-d#307"]?.object?["newCommits"] == nil)

        // An empty state, and the file of an older app, write none of the three keys.
        let new: Set<String> = ["reviewedFrom", "reviewed", "cleared"]
        #expect(try saved(ReviewsState()).keys.filter(new.contains).isEmpty)
        let old = try stored(FixtureFiles.data("state-first-release"))
        expectEqual(old.dropped, [])
        #expect(try saved(old.state).keys.filter(new.contains).isEmpty)

        // The fold names of the panel map back to their verdicts, as the state names do.
        for verdict in [ReviewVerdict.approve, .comment, .requestChanges] {
            expectEqual(ReviewVerdict(foldName: verdict.foldName), verdict)
            expectEqual(ReviewVerdict(stateName: verdict.stateName), verdict)
        }
        let order: [ReviewVerdict] = [.requestChanges, .comment, .approve]
        expectEqual(order.map(\.foldName), ["requestChanges", "comment", "approve"])
        #expect(ReviewVerdict(foldName: "APPROVED") == nil)
        #expect(ReviewVerdict(stateName: "DISMISSED") == nil)
    }

    // The file says so beside the verdict that an older Bifrost knows, and your next approval ends
    // it.
    @Test func aDismissedReviewIsKeptAndANewApprovalEndsIt() throws {
        var state = ReviewsState()
        let dismissed = try pr(try fixture().reviewed, 305)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [dismissed]), now: later(1))
        try expectEqual(state.reviewed[key(305)]?.isDismissed, true)
        let fields = try #require(try saved(state)["reviewed"]?.object)
        let mark = try #require(fields["owner-a/repo-d#305"])
        #expect(mark.object?["verdict"] == "COMMENTED" && mark.object?["dismissed"] == true)
        var dropped = DroppedFields()
        try expectEqual(ReviewedMark(stored: mark, dropped: &dropped), state.reviewed[key(305)])
        var again = dismissed
        again.yours = YourReview(verdict: .approve, at: later(1), commit: R.head)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [again]), now: later(2))
        let now = try #require(try state.reviewed[key(305)])
        #expect(now.verdict == .approve && !now.isDismissed)
        #expect(now.stored.object?["dismissed"] == nil)
    }

    @Test func aDamagedMarkGoesAndTheRestStay() throws {
        let good: [String: Any] = [
            "title": "Add a retry to the upload", "author": "author-b", "verdict": "APPROVED",
            "reviewedAt": 1_764_000_000_000, "updatedAt": 1_764_100_000_000, "newCommits": 2,
        ]
        func with(_ key: String, _ value: Any?) -> [String: Any] {
            var mark = good
            mark[key] = value
            return mark
        }
        let data = try file([
            "reviewedFrom": 1_763_000_000_000,
            "reviewed": [
                "owner-a/repo-d#301": good,
                "owner-a/repo-d#302": with("verdict", "MAYBE"),
                "owner-a/repo-d#303": with("title", nil),
                "owner-a/repo-d#304": with("newCommits", "two"),
                "owner-a/repo-d#305": with("newCommits", 0),
                "owner-a/repo-d#306": with("closure", "open"),
                "owner-a/repo-d#307": with("closedAt", "yesterday"),
                "owner-a/repo-d#308": with("reviewedAt", 1e300),
                "owner-a/repo-d#309": "not a mark",
                "not a key": good,
            ],
            "cleared": ["owner-a/repo-d#310": 1_764_200_000_000, "owner-a/repo-d#311": "soon"],
            "hidden": ["owner-a/repo-d#312": 1_764_300_000_000],
        ])
        let read = try stored(data)
        expectEqual(read.dropped, ["cleared", "reviewed"])
        expectEqual(numbers(read.state.reviewed), [301])
        try expectEqual(read.state.reviewed[key(301)]?.since, .count(2))
        expectEqual(numbers(read.state.cleared), [310])
        #expect(read.state.reviewedFrom != nil && read.state.hidden.count == 1)

        // Null reads as no value, and a time that isn't one drops only the first run.
        let odd = try stored(
            file([
                "reviewedFrom": "soon",
                "reviewed": ["owner-a/repo-d#301": with("closure", NSNull())],
            ]))
        expectEqual(odd.dropped, ["reviewedFrom"])
        #expect(odd.state.reviewedFrom == nil && odd.state.reviewed.count == 1)
        let wrong = try stored(file(["reviewed": [good], "cleared": 5]))
        expectEqual(wrong.dropped, ["cleared", "reviewed"])
        #expect(wrong.state.reviewed.isEmpty && wrong.state.cleared.isEmpty)
    }

    @Test func theMapsKeepTheirNewest1000() throws {
        let base = now
        func at(_ index: Int) -> Date { base.addingTimeInterval(Double(index) * 60) }
        var marks: [String: Any] = [:]
        var clears: [String: Any] = [:]
        for index in 0...ReviewsState.maxReviewed {
            marks["owner-a/repo-e#\(index + 1)"] = mark(index + 1, at: at(index)).stored.plain
            clears["owner-a/repo-f#\(index + 1)"] = milliseconds(at(index))
        }
        let read = try stored(file(["reviewed": marks, "cleared": clears]))
        expectEqual(read.dropped, [])
        #expect(read.state.reviewed.count == 1_000 && read.state.cleared.count == 1_000)
        // The oldest of each goes.
        #expect(try read.state.reviewed[R.key("owner-a/repo-e#1")] == nil)
        #expect(try read.state.reviewed[R.key("owner-a/repo-e#2")] != nil)
        #expect(try read.state.cleared[R.key("owner-a/repo-f#1")] == nil)

        // A new review, a poll or a clear keeps the caps too.
        var state = read.state
        let pull = try R.pull("owner-a/repo-d#309")
        state.noteReview(pull, ConfirmedReview(.approve, head: R.head), now: at(2_000))
        #expect(state.reviewed.count == 1_000 && state.reviewed[pull.key] != nil)
        #expect(try state.reviewed[R.key("owner-a/repo-e#2")] == nil)
        var polled = try pr(try fixture().reviewed, 301)
        polled.yours?.at = at(2_001)
        state.recordReviewed(PollAnswer(viewer: R.viewer, reviewed: [polled]), now: at(2_001))
        #expect(try state.reviewed.count == 1_000 && state.reviewed[key(301)] != nil)
        #expect(try state.reviewed[R.key("owner-a/repo-e#3")] == nil)
        state.clearReviewed([pull.key], now: at(2_002))
        #expect(state.cleared.count == 1_000 && state.cleared[pull.key] == at(2_002))
        #expect(try state.cleared[R.key("owner-a/repo-f#2")] == nil)
    }
}

extension JSONValue {
    // The value as the objects JSONSerialization takes, for a hand-built file.
    fileprivate var plain: Any {
        switch self {
        case .null: NSNull()
        case .bool(let flag): flag
        case .int(let number): number
        case .double(let number): number
        case .string(let text): text
        case .array(let items): items.map(\.plain)
        case .object(let fields): fields.mapValues(\.plain)
        }
    }
}
