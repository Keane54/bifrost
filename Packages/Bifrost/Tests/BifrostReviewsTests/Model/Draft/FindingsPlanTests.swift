// What the Review panel posts with a review of Claude's findings (docs/behaviour/reviews.md, "The
// Review panel"): the post of the ticks and the summary, its checks, the fresh check of the PR,
// the guard of the one write and the texts of the refusals.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

struct FindingsPlanTests {
    private let findings = FlowFixture.findings

    private func fresh(
        author: String = "user-a", state: PRLifecycle = .open, head: CommitID? = nil,
        pending: PendingDraft? = nil, url: String = "https://github.com/Owner-A/Repo-A/pull/7"
    ) throws -> FreshPR {
        FreshPR(
            account: Rows.viewer, id: try ReviewData.node("PR_node7"), url: url, state: state,
            author: author, headSHA: try head ?? ReviewData.commit(), pending: pending)
    }

    // Claude's mark on the head with the note and the findings: Approve with no draft, unless the
    // test gives other values.
    private func claudeMark(
        _ value: Recommendation = .approve, review: String? = nil, deleted: Bool = false
    ) throws -> RecommendationMark {
        RecommendationMark(
            value: value, why: "the retry change is correct", headSHA: try ReviewData.commit(),
            reviewID: try review.map(ReviewData.node), at: Rows.now, deleted: deleted,
            note: FlowFixture.note, findings: FlowFixture.findings)
    }

    private func pending() throws -> PendingDraft {
        PendingDraft(id: try ReviewData.node("PRR_mine"), body: "", commit: try ReviewData.commit())
    }

    // The summary comes first, then the paragraph of each ticked finding with no line comment.
    // Each ticked finding on the diff is one line comment. An unticked finding, and an index that
    // is not a finding, give nothing.
    @Test func thePostHoldsOnlyTheTickedFindingsAndTheSummary() throws {
        let post = FindingsPlan.post(findings, ticked: [2, 0, 9, -1], summary: "Looks good.")
        let bug = try #require(findings[0].comment)
        #expect(
            post == ReviewPost(body: "Looks good.\n\nNo test covers the retry.", threads: [bug]))
        #expect(bug.startLine == 10 && bug.line == 12 && bug.body == findings[0].body)
        // The ticked findings go in the order of the list.
        let both = FindingsPlan.post(findings, ticked: [2, 1], summary: " ")
        #expect(
            both.body
                == "`src/b.swift` line 40: This log line names the wrong file.\n\n"
                + "No test covers the retry.")
        #expect(both.threads.isEmpty)
        // Nothing ticked and no summary: an empty post, which is a plain approval.
        #expect(FindingsPlan.post(findings, ticked: [], summary: "\n").isEmpty)
        #expect(FindingsPlan.post([], ticked: [0], summary: "").isEmpty)
        #expect(!FindingsPlan.post(findings, ticked: [], summary: "Thanks.").isEmpty)
    }

    // A finding whose line the diff does not show goes in the review text with its path and line,
    // because GitHub refuses a whole review with a comment on such a line.
    @Test func aFindingOffTheDiffGoesInTheReviewText() {
        let post = FindingsPlan.post(findings, ticked: [1], summary: "")
        #expect(post.threads.isEmpty)
        #expect(post.body == "`src/b.swift` line 40: This log line names the wrong file.")
        // A finding on the diff is a line comment, never a paragraph.
        let onDiff = FindingsPlan.post(findings, ticked: [0, 3], summary: "")
        #expect(onDiff.body.isEmpty)
        #expect(onDiff.threads == findings.compactMap(\.comment))
    }

    @Test func aFindingWithNoPlaceGoesInTheReviewText() {
        let post = FindingsPlan.post(findings, ticked: [2], summary: "")
        #expect(post == ReviewPost(body: "No test covers the retry.", threads: []))
    }

    // With every finding ticked and a summary, neither the review text nor a line comment holds
    // Claude's private note, and nor does the write of the guard.
    @Test func thePostNeverHoldsTheNote() throws {
        let mark = try claudeMark()
        let post = FindingsPlan.post(
            mark.findings, ticked: Set(mark.findings.indices), summary: "Looks good.")
        #expect(post.threads.count == 2)
        #expect(!post.body.contains(FlowFixture.note))
        #expect(post.threads.allSatisfy { !$0.body.contains(FlowFixture.note) })
        let write = try #require(
            FindingsPlan.write(
                try fresh(), pr: try ReviewData.pr(), mark: mark,
                run: FlowFixture.run(
                    mark, ticked: Set(mark.findings.indices), summary: "Looks good."),
                event: .comment, click: UserClick()))
        #expect(!String(decoding: write.input, as: UTF8.self).contains(FlowFixture.note))
    }

    // A stored mark's findings lose their AI credit in the post, so does the
    // review of its run, and a finding that was nothing but credit gives nothing
    // (docs/behaviour/reviews.md, "AI credit").
    @Test func aStoredMarksFindingsPostWithoutAICredit() throws {
        var mark = try claudeMark()
        mark.findings[0].body += "\n\nCo-Authored-By: Claude <noreply@anthropic.com>"
        mark.findings[1].body = "Generated with Claude Code"
        mark.findings[2].body += "\n\n\u{1F916} Generated with Claude Code"
        let post = FindingsPlan.post(mark.findings, ticked: [0, 1, 2], summary: "")
        let bug = try #require(findings[0].comment)
        #expect(post == ReviewPost(body: "No test covers the retry.", threads: [bug]))
        let sent = FindingsPlan.review(FlowFixture.run(mark, ticked: [0, 1, 2]), .comment)
        #expect(sent.body == post.body && sent.comments == post.threads)
    }

    // Request changes needs a summary that the user typed. Line comments alone are not enough,
    // and nor is a review text of ticked findings off the diff or with no place.
    @Test func requestChangesNeedsATypedSummary() {
        func problem(_ ticked: Set<Int>, _ summary: String) -> FindingsRefusal? {
            FindingsPlan.problem(
                FindingsPlan.post(findings, ticked: ticked, summary: summary), summary: summary,
                event: .requestChanges)
        }
        #expect(problem([], " \n") == .needsSummary)
        #expect(problem([0, 3], "") == .needsSummary)
        #expect(problem([1], "") == .needsSummary)
        #expect(problem([1, 2], "\t") == .needsSummary)
        #expect(problem([0], "Please fix the loop.") == nil)
        #expect(problem([], "Please add a test.") == nil)
    }

    // Comment needs a review text or a line comment. An empty Approve is a plain approval.
    @Test func aCommentNeedsATextOrAComment() {
        let empty = FindingsPlan.post(findings, ticked: [], summary: "  ")
        #expect(FindingsPlan.problem(empty, summary: "  ", event: .comment) == .empty)
        let line = FindingsPlan.post(findings, ticked: [0], summary: "")
        #expect(FindingsPlan.problem(line, summary: "", event: .comment) == nil)
        let text = FindingsPlan.post(findings, ticked: [], summary: "Thanks.")
        #expect(FindingsPlan.problem(text, summary: "Thanks.", event: .comment) == nil)
        let offDiff = FindingsPlan.post(findings, ticked: [1], summary: "")
        #expect(FindingsPlan.problem(offDiff, summary: "", event: .comment) == nil)
        #expect(FindingsPlan.problem(empty, summary: "  ", event: .approve) == nil)
    }

    // GitHub refuses a review text or a line comment over its limit, in UTF-16 units.
    @Test func aPostOverTheLimitIsRefused() {
        let limit = ReviewResult.maxReviewBody
        #expect(limit == 65_536)
        let over = ReviewPost(body: String(repeating: "a", count: limit + 1), threads: [])
        let full = ReviewPost(body: String(repeating: "a", count: limit), threads: [])
        for event in [ReviewEvent.approve, .comment, .requestChanges] {
            #expect(FindingsPlan.problem(over, summary: over.body, event: event) == .tooLong)
            #expect(FindingsPlan.problem(full, summary: full.body, event: event) == nil)
        }
        // One emoji is two UTF-16 units.
        let wide = ReviewPost(body: String(repeating: "a", count: limit - 1) + "😀", threads: [])
        #expect(FindingsPlan.problem(wide, summary: wide.body, event: .comment) == .tooLong)
        let thread = DraftComment(
            path: "src/a.swift", line: 1, side: .right,
            body: String(repeating: "a", count: limit + 1))
        let longThread = ReviewPost(body: "Summary.", threads: [thread])
        #expect(
            FindingsPlan.problem(longThread, summary: "Summary.", event: .requestChanges)
                == .tooLong)
    }

    // The first rule that holds wins: closed, own PR, no result here, a moved head, then a pending
    // review of the user. What the agent suggests doesn't matter.
    @Test func theFreshCheckRefusesAClosedPRAMovedHeadOrAPendingReview() throws {
        func refusal(_ read: FreshPR, _ mark: RecommendationMark) -> FindingsRefusal? {
            FindingsPlan.refusal(read, viewer: Rows.viewer, mark: mark)
        }
        let moved = try ReviewData.commit(ReviewData.oldHex)
        let mine = try pending()
        let closed = try fresh(author: Rows.viewer, state: .merged, head: moved, pending: mine)
        #expect(refusal(closed, try claudeMark()) == .closed)
        let own = try fresh(author: Rows.viewer.uppercased(), head: moved, pending: mine)
        #expect(refusal(own, try claudeMark()) == .ownPR)
        let changed = try fresh(head: moved, pending: mine)
        #expect(refusal(changed, try claudeMark(.comment)) == .headMoved)
        #expect(refusal(try fresh(), try claudeMark(review: "PRR_claude")) == .notOffered)
        #expect(refusal(try fresh(), try claudeMark(.requestChanges, deleted: true)) == .notOffered)
        #expect(refusal(changed, try claudeMark()) == .headMoved)
        #expect(refusal(try fresh(pending: mine), try claudeMark()) == .pendingReview)
        for value in FindingsFlowTests.suggestions {
            #expect(refusal(try fresh(), try claudeMark(value)) == nil)
        }
    }

    // The write goes only to the PR of the row, for the run that left the mark, on its commit while
    // that's the head, with no pending review and no draft on GitHub.
    @Test func theWriteOnlyGoesToTheReviewedCommitOfTheRow() throws {
        let pr = try ReviewData.pr()
        let click = UserClick()
        for value in FindingsFlowTests.suggestions {
            let mark = try claudeMark(value)
            let run = FlowFixture.run(mark, ticked: [0, 1, 3], summary: "Summary.")
            let post = FindingsPlan.post(mark.findings, ticked: [0, 1, 3], summary: "Summary.")
            for event in FindingsFlowTests.verdicts {
                #expect(
                    FindingsPlan.write(
                        try fresh(), pr: pr, mark: mark, run: run, event: event, click: click)
                        == .reviewCommit(
                            pr: try ReviewData.node("PR_node7"), commit: try ReviewData.commit(),
                            event: event, body: post.body, threads: post.threads, click: click))
            }
        }
        let mark = try claudeMark()
        func write(
            _ read: FreshPR, mark: RecommendationMark? = nil, run: RecommendationMark? = nil
        ) throws -> GitHubWrite? {
            let mark = try mark ?? claudeMark()
            return FindingsPlan.write(
                read, pr: pr, mark: mark, run: FlowFixture.run(run ?? mark, ticked: [0]),
                event: .comment, click: click)
        }
        #expect(try write(fresh()) != nil)
        #expect(try write(fresh(url: "https://github.com/Owner-A/Repo-A/pull/8")) == nil)
        #expect(try write(fresh(pending: pending())) == nil)
        #expect(try write(fresh(head: ReviewData.commit(ReviewData.oldHex))) == nil)
        #expect(try write(fresh(), mark: claudeMark(review: "PRR_claude")) == nil)
        #expect(try write(fresh(), mark: claudeMark(.comment, deleted: true)) == nil)
        // The run of another round, or of another commit.
        var other = mark
        other.at = Rows.at(-90)
        #expect(try write(fresh(), run: other) == nil)
        other = mark
        other.headSHA = try ReviewData.commit(ReviewData.oldHex)
        #expect(try write(fresh(), run: other) == nil)
    }

    // A write that GitHub can have made is unknown, and a poll shows the truth. A refusal of
    // GitHub with its line has the Event log for the details.
    @Test func aFailedWriteSaysIfTheReviewMayHaveGone() {
        #expect(FindingsPlan.failure(.unknownOutcome("HTTP 502")) == .unknown)
        #expect(FindingsPlan.failure(.timedOut) == .unknown)
        #expect(FindingsPlan.failure(.badAnswer) == .unknown)
        #expect(FindingsPlan.failure(.refused("Can not comment")) == .refusedByGitHub)
        #expect(FindingsPlan.failure(.refused("")) == .notSent(.refused("")))
        #expect(FindingsPlan.failure(.notLoggedIn) == .notSent(.notLoggedIn))
        let changed: [FindingsRefusal] = [
            .unknown, .differs, .approveRefused(.unknown), .approveRefused(.notApproved),
        ]
        #expect(changed.allSatisfy { $0.mayHaveChanged })
        let unchanged: [FindingsRefusal] = [
            .notOffered, .busy, .refusedByGitHub, .notSent(.notLoggedIn), .guardRefused,
            .readFailed(.timedOut), .approveRefused(.ciRunning), .approveRefused(.busy),
        ]
        #expect(!unchanged.contains { $0.mayHaveChanged })
    }

    // The texts of the error line of the findings form, as the user approved them.
    @Test func eachRefusalHasTheApprovedText() {
        let texts: [(FindingsRefusal, String)] = [
            (
                .notOffered,
                "You can't send this review right now, its row in the Reviews panel shows why."
            ),
            (.busy, "A review of this pull request is still sending, so try again once it's done."),
            (.closed, "This pull request has been closed or merged, so the review wasn't sent."),
            (.ownPR, "You can't review your own pull request, so the review wasn't sent."),
            (
                .headMoved,
                "This pull request has changed since this review, so you'll need a new review "
                    + "before sending."
            ),
            (.pendingReview, ApproveRefusal.pendingReview.message),
            (.needsSummary, "Add a summary to request changes."),
            (.empty, "Add a summary or tick a finding before you comment."),
            (.blankFinding, "A finding you ticked has no text. Add some, or untick it."),
            (
                .tooLong,
                "This review is too long for GitHub, so untick some findings or shorten the "
                    + "summary."
            ),
            (
                .guardRefused,
                "This review didn't match the findings, so Bifrost stopped it and nothing was "
                    + "posted."
            ),
            (
                .readFailed(.timedOut),
                "Bifrost couldn't load this pull request from GitHub, so the review wasn't sent. "
                    + GitHubError.timedOut.message
            ),
            (
                .changed,
                "This review changed while Bifrost was getting ready to send it, so nothing was "
                    + "sent. Check it, then send it again."
            ),
            (.approveRefused(.changed), FindingsRefusal.changed.message),
            (.refusedByGitHub, "GitHub rejected the review, check the Event log for details."),
            (
                .unknown,
                "Bifrost can't tell whether GitHub saved your review, so click Refresh to check."
            ),
            (
                .differs,
                "Your review was submitted, but it differs from your draft. Check it on GitHub."
            ),
            (
                .notSent(.notLoggedIn),
                "Bifrost couldn't send this review. " + GitHubError.notLoggedIn.message
            ),
            (.approveRefused(.ciRunning), ApproveRefusal.ciRunning.message),
        ]
        for (refusal, text) in texts {
            #expect(refusal.message == text)
        }
        #expect(
            ApproveRefusal.pendingReview.message
                == "You have a pending review on GitHub. Submit or delete it before submitting "
                + "this one.")
        #expect(
            ApproveRefusal.busy.message
                == "This pull request is still being approved, so try again once it's done.")
        #expect(!ApproveRefusal.busy.mayHaveApproved)
    }
}
