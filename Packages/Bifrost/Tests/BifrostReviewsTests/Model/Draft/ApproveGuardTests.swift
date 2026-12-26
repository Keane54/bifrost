// The checks and the guard of the Approve button (docs/behaviour/reviews.md, "Approve"): the read
// of the fresh PR, the refusals in their order, the one write of each mark and its result.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

struct ApproveGuardTests {
    private let head = String(repeating: "c", count: 40)

    // What a whole review was compared with: one merge base, for the branch the PR is for.
    private func base(_ branch: String = "main", merges: Int = 1) throws -> ReviewedBase {
        let bases = [try ReviewData.commit(ReviewData.oldHex), try ReviewData.commit()]
        return ReviewedBase(branch: branch, mergeBases: Array(bases.prefix(merges)))
    }

    private func fresh(
        author: String = "user-a", ci: Rollup = .passed, pending: PendingDraft? = nil,
        opinions: [ViewerOpinion] = [], url: String = "https://github.com/Owner-A/Repo-A/pull/7",
        testMerge: TestMerge = .made(.absent)
    ) throws -> FreshPR {
        FreshPR(
            account: Rows.viewer, id: try ReviewData.node("PR_node7"), url: url, author: author,
            headSHA: try ReviewData.commit(), target: "main",
            checks: HeadChecks(rollup: ci, onHead: true, testMerge: testMerge),
            toCome: .none, pending: pending, opinions: opinions)
    }

    private func mark(_ value: Recommendation, review: String? = nil, deleted: Bool = false)
        throws -> RecommendationMark
    {
        RecommendationMark(
            value: value, why: "", headSHA: try ReviewData.commit(),
            reviewID: try review.map(ReviewData.node), at: Rows.now, deleted: deleted,
            target: "main")
    }

    // Claude's Approve mark with the note and the findings: no draft, unless the test gives one.
    private func findingsMark(review: String? = nil) throws -> RecommendationMark {
        RecommendationMark(
            value: .approve, why: "", headSHA: try ReviewData.commit(),
            reviewID: try review.map(ReviewData.node), at: Rows.now, note: FlowFixture.note,
            findings: FlowFixture.findings, target: "main")
    }

    private func refusal(
        _ read: FreshPR, _ mark: RecommendationMark
    ) throws -> ApproveRefusal? {
        ApproveGuard.refusal(
            read, viewer: Rows.viewer, mark: mark, base: try base())
    }

    private func write(
        _ read: FreshPR, pr: PRKey, mark: RecommendationMark,
        click: UserClick
    ) throws -> GitHubWrite? {
        ApproveGuard.write(read, pr: pr, mark: mark, base: try base(), click: click)
    }

    // The last look before the write holds each rule of a whole review by itself too.
    @Test func onlyAWholeReviewGivesAnApproval() throws {
        let (pr, click, mark) = (try ReviewData.pr(), UserClick(), try mark(.approve))
        let bases: [(ReviewedBase?, Bool)] = [
            (nil, false), (try base(merges: 0), false), (try base(merges: 2), false),
            (try base("basket-v2"), false), (try base(), true),
        ]
        for (base, isWhole) in bases {
            let refusal = ApproveGuard.refusal(
                try fresh(), viewer: Rows.viewer, mark: mark, base: base)
            expectEqual(refusal, (isWhole ? nil : .notWhole))
            let write = ApproveGuard.write(
                try fresh(), pr: pr, mark: mark, base: base, click: click)
            expectEqual((write != nil), isWhole)
        }
    }

    // The read keeps each field, takes the CI of the latest commit, and reads only a pending
    // review of the viewer. An answer with errors, or with no head, fails.
    @Test func theFreshReadDecodes() throws {
        let pr = try ReviewData.pr()
        let data = DraftAnswers.fresh(
            pr, author: "user-a", head: try ReviewData.commit(), ci: "SUCCESS",
            pending: .init(id: "PRR_1", body: "Hi.", commit: try ReviewData.commit()),
            opinions: [.init(state: "APPROVED", commit: try ReviewData.commit(), at: Rows.now)],
            own: ["PRR_0"])
        let read = try FreshPR.decode(data).get()
        #expect(read.key == pr && read.state == .open && read.author == "user-a")
        let first = try ReviewData.node("PRR_1")
        #expect(read.account == Rows.viewer && read.checks.verdict == .passed)
        expectEqual(read.pending?.id, first)
        #expect(read.opinions.map(\.state) == [.approved] && read.ownReviews == ["PRR_0"])
        let other = DraftAnswers.fresh(
            pr, head: try ReviewData.commit(),
            pending: .init(id: "PRR_2", commit: try ReviewData.commit(), mine: false))
        #expect(try FreshPR.decode(other).get().pending == nil)
        let errors = DraftAnswers.json(["errors": [["message": "Bad."]], "data": .null])
        expectEqual(FreshPR.decode(errors), .failure(.refused("Bad.")))
        // GitHub can give an error next to a null result, which isn't a commit with no checks.
        let whole = DraftAnswers.fresh(pr, head: try ReviewData.commit(), ci: nil)
        try expectEqual(FreshPR.decode(whole).get().checks.verdict, .noChecks)
        var part = try #require(try JSONDecoder().decode(JSONValue.self, from: whole).object)
        part["errors"] = [["message": "Checks timed out."]]
        expectEqual(
            FreshPR.decode(DraftAnswers.json(.object(part))),
            .failure(.refused("Checks timed out.")))
        let noHead = DraftAnswers.json([
            "data": ["repository": ["pullRequest": ["id": "PR_1", "state": "OPEN"]]]
        ])
        expectEqual(FreshPR.decode(noHead), .failure(.badAnswer))
    }

    // Once the head has passed, GitHub's test merge decides too. Without a result of its own, or
    // with no such commit at all, it stops nothing. While GitHub still works it out, or when
    // Bifrost can't read it, nothing goes. It never makes up for a head that hasn't passed.
    @Test func theTestMergeHasToPassToo() throws {
        let (pr, click, mark) = (try ReviewData.pr(), UserClick(), try mark(.approve))
        let table: [(TestMerge, ApproveRefusal?)] = [
            (.none, nil), (.made(.absent), nil), (.made(.passed), nil),
            (.made(.failing), .ciFailing), (.made(.running), .ciRunning),
            (.beingMade, .mergeUnsettled), (.made(.unread), .checksUnread),
            (.unread, .checksUnread),
        ]
        for (merge, expected) in table {
            let read = try fresh(testMerge: merge)
            try expectEqual(refusal(read, mark), expected, "\(merge)")
            expectEqual(
                (try write(read, pr: pr, mark: mark, click: click) != nil), (expected == nil))
            try expectEqual(refusal(try fresh(ci: .failing, testMerge: merge), mark), .ciFailing)
            try expectEqual(refusal(try fresh(ci: .absent, testMerge: merge), mark), .noChecks)
        }
    }

    // The first rule that holds wins: closed, own PR, no Approve mark, a moved head, CI, an
    // approval of the head, then a pending review.
    @Test func theRefusalsComeInTheirOrder() throws {
        let commit = try ReviewData.commit()
        var closed = try fresh(author: Rows.viewer)
        closed.state = .closed
        try expectEqual(refusal(closed, try mark(.approve)), .closed)
        let own = try fresh(author: Rows.viewer.uppercased())
        try expectEqual(refusal(own, try mark(.approve)), .ownPR)
        try expectEqual(
            refusal(try fresh(), try mark(.comment)),
            .notSuggested)
        var moved = try fresh(ci: .failing)
        moved.headSHA = try ReviewData.commit(ReviewData.oldHex)
        try expectEqual(refusal(moved, try mark(.approve)), .headMoved)
        try expectEqual(
            refusal(try fresh(ci: .running), try mark(.approve)),
            .ciRunning)
        let approved = try fresh(
            opinions: [ViewerOpinion(state: .approved, commit: head, submittedAt: Rows.now)])
        try expectEqual(
            refusal(approved, try mark(.approve)),
            .alreadyApproved)
        let mine = PendingDraft(id: try ReviewData.node("PRR_mine"), body: "", commit: commit)
        try expectEqual(
            refusal(try fresh(pending: mine), try mark(.approve)),
            .pendingReview)
        #expect(try refusal(try fresh(), try mark(.approve)) == nil)
    }

    // The write goes only to the PR of the address that GitHub gave, and only on the reviewed
    // commit.
    @Test func theWriteGoesOnlyToTheRowAndTheReviewedCommit() throws {
        let pr = try ReviewData.pr()
        let click = UserClick()
        try expectEqual(
            self.write(try fresh(), pr: pr, mark: try mark(.approve), click: click),
            .approveCommit(
                pr: try ReviewData.node("PR_node7"), commit: try ReviewData.commit(),
                click: click))
        #expect(
            try self.write(
                try fresh(url: "https://github.com/Owner-A/Repo-A/pull/8"), pr: pr,
                mark: try mark(.approve), click: click) == nil)
        let notLink = try fresh(url: "not a link")
        #expect(try self.write(notLink, pr: pr, mark: try mark(.approve), click: click) == nil)
        let comment = try mark(.comment)
        #expect(try self.write(try fresh(), pr: pr, mark: comment, click: click) == nil)
        var moved = try fresh()
        moved.headSHA = try ReviewData.commit(ReviewData.oldHex)
        #expect(try self.write(moved, pr: pr, mark: try mark(.approve), click: click) == nil)
        // Without a pass of the head nothing goes, even past the check above.
        for ci in [Rollup.failing, .running, .absent, .unread] {
            let read = try fresh(ci: ci)
            #expect(try self.write(read, pr: pr, mark: try mark(.approve), click: click) == nil)
        }
        var behind = try fresh()
        behind.checks.onHead = false
        #expect(try self.write(behind, pr: pr, mark: try mark(.approve), click: click) == nil)
        for toCome in [PendingChecks.running, .notReported(["deploy"]), .unread] {
            var read = try fresh()
            read.toCome = toCome
            #expect(try self.write(read, pr: pr, mark: try mark(.approve), click: click) == nil)
        }
        // A deleted draft approves the head with no text.
        let deleted = try mark(.requestChanges, deleted: true)
        #expect(ApproveGuard.isApprovable(deleted))
        #expect(try self.write(try fresh(), pr: pr, mark: deleted, click: click) != nil)
    }

    // Nothing approves against the agent's suggestion from the row.
    @Test func theRowNeverApprovesAgainstTheSuggestion() throws {
        for value in [Recommendation.comment, .requestChanges] {
            let mark = try mark(value)
            expectEqual(try refusal(try fresh(), mark), .notSuggested)
            let write = try write(
                try fresh(), pr: try ReviewData.pr(), mark: mark, click: UserClick())
            #expect(write == nil)
        }
    }

    // Approve never submits a draft review: Claude's old Approve draft opens on GitHub.
    // So a mark with a draft gives no write, also when the draft is the
    // pending review on the head, and the fresh check refuses it before the head and CI.
    @Test func aMarkWithADraftNeverGivesAWrite() throws {
        let pr = try ReviewData.pr()
        let click = UserClick()
        let claude = try findingsMark(review: "PRR_claude")
        let draft = PendingDraft(
            id: try ReviewData.node("PRR_claude"), body: "", commit: try ReviewData.commit())
        let pending = try fresh(pending: draft)
        for read in [pending, try fresh()] {
            #expect(try self.write(read, pr: pr, mark: claude, click: click) == nil)
        }
        let old = try mark(.approve, review: "PRR_claude")
        #expect(try self.write(pending, pr: pr, mark: old, click: click) == nil)
        try expectEqual(refusal(pending, old), .notSuggested)
        try expectEqual(refusal(try fresh(), claude), .notSuggested)
        var moved = try fresh(ci: .running, pending: draft)
        moved.headSHA = try ReviewData.commit(ReviewData.oldHex)
        try expectEqual(refusal(moved, old), .notSuggested)
        var closed = pending
        closed.state = .closed
        try expectEqual(refusal(closed, old), .closed)
    }

    // The texts for what may be on GitHub already, and what the user can do about it.
    @Test func whatMayBeThereSaysWhatToDo() {
        let texts: [(ApproveRefusal, String, Bool)] = [
            (
                .waitsForPoll,
                "Bifrost can't tell whether GitHub saved your review, so click Refresh to check.",
                false
            ),
            (
                .unclear,
                "GitHub has a new review of yours that isn't the same as the one you sent, so "
                    + "Bifrost can't tell whether yours went. Look on GitHub, then say whether "
                    + "it's there.", true
            ),
            (
                .resultUnread,
                "Bifrost can't read this review, so it can't show or send it. Nothing you typed on "
                    + "it is deleted. Start a new review, or review on GitHub.", true
            ),
            (
                .pendingReview,
                "You have a pending review on GitHub. Submit or delete it before submitting this "
                    + "one.", true
            ),
        ]
        for (refusal, text, links) in texts {
            expectEqual(refusal.message, text)
            expectEqual(refusal.linksToGitHub, links)
        }
    }

    // An approval in the answer is done. A review in another state is not an approval, and an
    // answer with no review is unknown.
    @Test func theResultOfTheWrite() throws {
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: try ReviewData.commit(),
            click: UserClick())
        let approved = DraftAnswers.written(write, state: "APPROVED")
        #expect(ApproveGuard.outcome(approved, of: write) == nil)
        expectEqual(
            ApproveGuard.outcome(DraftAnswers.written(write, state: "COMMENTED"), of: write),
            .notApproved)
        expectEqual(ApproveGuard.outcome(Data("{}".utf8), of: write), .unknown)
        #expect(ApproveRefusal.unknown.mayHaveApproved)
        #expect(ApproveRefusal.notApproved.mayHaveApproved)
        #expect(!ApproveRefusal.refusedByGitHub.mayHaveApproved)
    }
}
