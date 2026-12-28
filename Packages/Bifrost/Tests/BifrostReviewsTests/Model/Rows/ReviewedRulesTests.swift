import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The rows of the Reviewed and Closed tabs (ReviewedRules.swift). Each test builds its kept
// reviewed PRs, the marks that ReviewedMarks.swift keeps until they're cleared, straight into the
// state, and uses the fixed now of the row tests.

private typealias R = Rows

private func key(_ number: Int, repo: String = "owner-a/repo-a") throws -> PRKey {
    try R.key("\(repo)#\(number)")
}

// A kept reviewed PR, with its times in minutes from now. It's open unless it has a closure.
private func kept(
    _ verdict: ReviewVerdict, reviewed: Double = -120, updated: Double = -60,
    since: CommitsSince = .none, closure: PRClosure? = nil, closed: Double? = nil
) -> ReviewedMark {
    ReviewedMark(
        title: "A change", author: "author-b", verdict: verdict, reviewedAt: R.at(reviewed),
        updatedAt: R.at(updated), since: since, closure: closure, closedAt: closed.map(R.at))
}

private func keeping(_ marks: [PRKey: ReviewedMark]) -> ReviewsState {
    var state = ReviewsState()
    state.reviewed = marks
    return state
}

private func reviewedRows(
    _ state: ReviewsState, _ config: ReviewsConfig = ReviewsConfig(), excluding: Set<PRKey> = []
) -> [ReviewRow] {
    ReviewRows.reviewed(state, config, excluding: excluding, now: R.now)
}

private func closedRows(
    _ state: ReviewsState, _ config: ReviewsConfig = ReviewsConfig(), excluding: Set<PRKey> = []
) -> [ReviewRow] {
    ReviewRows.closed(state, config, excluding: excluding, now: R.now)
}

private func numbers(_ rows: [ReviewRow]) -> [Int] {
    rows.map(\.id.number)
}

private func label(_ text: String, _ tone: RowTone, _ tip: String? = nil) -> RowLabel {
    RowLabel(text: text, tone: tone, tip: tip)
}

@Suite("the Reviewed and Closed rows", .testTimeLimit)
struct ReviewedRulesTests {
    // A re-requested PR shows on For review and not in Reviewed, so it's never in two tabs. The
    // same key leaves Closed too, and with nothing to exclude both PRs are back.
    @Test func aPRWithAToReviewRowStaysOutOfReviewed() throws {
        let marks = try [
            key(1): kept(.approve), key(2): kept(.comment),
            key(3): kept(.approve, closure: .merged, closed: -30),
        ]
        let state = keeping(marks)
        let toReview = try R.toReview(R.answer(toReview: [R.pull("owner-a/repo-a#1")]), state)
        expectEqual(numbers(toReview), [1])
        expectEqual(numbers(reviewedRows(state, excluding: Set(toReview.map(\.id)))), [2])
        expectEqual(numbers(reviewedRows(state)), [2, 1])
        let merged = try key(3)
        #expect(closedRows(state, excluding: [merged]).isEmpty)
        expectEqual(numbers(closedRows(state)), [3])
    }

    // The groups go Changes requested, Commented, Approved on Reviewed, and Merged, Closed on
    // Closed. A kind with no row has no group.
    @Test func theGroupsComeInTheirOrderAndAnEmptyOneGoes() throws {
        expectEqual(ReviewRows.groupOrder, [.requestChanges, .comment, .approve])
        let marks = try [
            key(1): kept(.approve), key(2): kept(.requestChanges), key(3): kept(.approve),
            key(4): kept(.comment, closure: .closed, closed: -5),
        ]
        let rows = reviewedRows(keeping(marks))
        expectEqual(
            rows.map(\.state),
            [
                RowState.reviewed(.requestChanges), RowState.reviewed(.approve),
                RowState.reviewed(.approve),
            ])
        let groups = ReviewRows.groups(rows)
        expectEqual(groups.map(\.kind), [.verdict(.requestChanges), .verdict(.approve)])
        expectEqual(groups.map { numbers($0.rows) }, [[2], [1, 3]])

        var all = marks
        let commented = try key(5)
        all[commented] = kept(.comment)
        expectEqual(
            ReviewRows.groups(reviewedRows(keeping(all))).map(\.kind),
            [.verdict(.requestChanges), .verdict(.comment), .verdict(.approve)])
        expectEqual(
            ReviewRows.groups(closedRows(keeping(marks))).map(\.kind), [.closure(.closed)])
        all[try key(6)] = kept(.approve, closure: .merged, closed: -60)
        all[try key(7)] = kept(.comment, closure: .merged, closed: -2)
        let ended = ReviewRows.groups(closedRows(keeping(all)))
        expectEqual(ended.map(\.kind), [.closure(.merged), .closure(.closed)])
        expectEqual(ended.map { numbers($0.rows) }, [[7, 6], [4]])
        #expect(ReviewRows.groups([]).isEmpty)
    }

    // Inside a group the newest update comes first, whenever you reviewed it, and two PRs updated
    // at the same time go by their keys. The group keeps that order.
    @Test func insideAGroupTheNewestUpdateComesFirst() throws {
        let marks = try [
            key(1): kept(.approve, reviewed: -5, updated: -300),
            key(2): kept(.approve, reviewed: -400, updated: -10),
            key(4): kept(.approve, updated: -100), key(3): kept(.approve, updated: -100),
        ]
        let rows = reviewedRows(keeping(marks))
        expectEqual(numbers(rows), [2, 3, 4, 1])
        expectEqual(ReviewRows.groups(rows).map { numbers($0.rows) }, [[2, 3, 4, 1]])
    }

    // A dismissed approval is no approval, and it isn't a comment either. It says so on Closed too.
    @Test func aDismissedApprovalSaysDismissed() throws {
        let status = label(
            "Review dismissed", .amber, "Your review of this pull request was dismissed on GitHub.")
        var mark = kept(.comment)
        mark.isDismissed = true
        try expectEqual(reviewedRows(keeping([key(1): mark])).map(\.status), [status])
        mark.closure = .merged
        try expectEqual(closedRows(keeping([key(1): mark])).map(\.status), [status])
    }

    // The amber note after the notes counts the commits that landed after your review, with its
    // tip, says only "New commits" when the count is unknown, and is missing with none.
    @Test func theSinceNoteCountsTheNewCommits() throws {
        let expected: [(CommitsSince, RowLabel?)] = [
            (.count(1), label("1 new commit", .amber, "1 new commit since your review.")),
            (.count(3), label("3 new commits", .amber, "3 new commits since your review.")),
            (.unknown, label("New commits", .amber, "New commits since your review.")),
            (.none, nil),
        ]
        for (since, note) in expected {
            let rows = try reviewedRows(keeping([key(1): kept(.comment, since: since)]))
            expectEqual(rows.map(\.since), [note], "\(since)")
        }
    }

    // A Reviewed row has line 1 as For review, with the author and when you reviewed it on line 2,
    // and shows your verdict in the words, colour and tip of the For review row that has it.
    @Test func theRowShowsYourVerdictWithItsColourAndTip() throws {
        let expected: [(ReviewVerdict, ToReviewState, RowLabel)] = [
            (
                .approve, .youApproved,
                label("You approved", .green, nil)
            ),
            (
                .requestChanges, .youRequestedChanges,
                label(
                    "You requested changes", .red,
                    nil)
            ),
            (
                .comment, .youCommented,
                label("You commented", .amber, nil)
            ),
        ]
        for (verdict, toReviewState, status) in expected {
            let row = try #require(try reviewedRows(keeping([key(7): kept(verdict)])).first)
            expectEqual(row.status, status, "\(verdict)")
            expectEqual(row.status.text, RowText.toReview(toReviewState, now: R.now))
            expectEqual(row.status.tip, RowText.tip(toReviewState))
            expectEqual(row.state, RowState.reviewed(verdict))
            expectEqual(row.tab, .reviewed)
        }
        let seven = try key(7)
        let row = try #require(reviewedRows(keeping([seven: kept(.approve)])).first)
        expectEqual(row.id, seven)
        expectEqual(row.repo, "repo-a")
        expectEqual(row.title, "A change")
        expectEqual(row.notes, ["author-b", "reviewed 2h ago"])
        #expect(row.dot == nil && row.tag == nil && row.review == nil && row.since == nil)
        #expect(!row.reviewable && row.approve == nil && row.draft == nil)
    }

    // A Closed row has Merged or Closed with its square, how long ago it closed, and your verdict.
    // The newest close comes first, and a PR with no close time goes by its last update. A Closed
    // row never has the commits note, and an open PR stays in Reviewed.
    @Test func closedRowsCarryTheirLabelAndComeNewestFirst() throws {
        let marks = try [
            key(1): kept(.approve, closure: .merged, closed: -300),
            key(2): kept(.requestChanges, since: .count(2), closure: .closed, closed: -30),
            key(3): kept(.comment, updated: -100, closure: .merged),
            key(4): kept(.approve),
            key(5): kept(.approve, closure: .merged, closed: -30),
        ]
        let rows = closedRows(keeping(marks))
        expectEqual(numbers(rows), [2, 5, 3, 1])
        expectEqual(
            rows.map(\.state),
            [
                RowState.closed(.closed, .requestChanges), RowState.closed(.merged, .approve),
                RowState.closed(.merged, .comment), RowState.closed(.merged, .approve),
            ])
        expectEqual(
            rows.map(\.review),
            [
                label("Closed", .dim), label("Merged", .accent), label("Merged", .accent),
                label("Merged", .accent),
            ])
        expectEqual(
            rows.map(\.notes),
            [
                ["author-b", "30m ago"], ["author-b", "30m ago"], ["author-b", "1h ago"],
                ["author-b", "5h ago"],
            ])
        #expect(rows.allSatisfy { $0.since == nil && $0.tab == .closed })
        expectEqual(rows.first?.status, RowText.verdict(.requestChanges, now: R.now))
        expectEqual(numbers(reviewedRows(keeping(marks))), [4])
    }

    // An ignored repository has no row in either tab, as on For review and My PRs.
    @Test func anIgnoredRepositoryHasNoRow() throws {
        let marks = try [
            key(1): kept(.approve), key(2): kept(.approve, closure: .merged, closed: -5),
            key(3, repo: "owner-b/repo-b"): kept(.approve),
            key(4, repo: "owner-b/repo-b"): kept(.comment, closure: .closed, closed: -5),
        ]
        let entry = try #require(IgnoreEntry("owner-b/*"))
        let config = ReviewsConfig(ignore: [entry])
        expectEqual(numbers(reviewedRows(keeping(marks), config)), [1])
        expectEqual(numbers(closedRows(keeping(marks), config)), [2])
        expectEqual(numbers(reviewedRows(keeping(marks))), [1, 3])
    }
}
