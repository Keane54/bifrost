// The rules of the draft form of the Review panel (docs/behaviour/reviews.md, "The Review panel"):
// the read of a draft page, the comments of the panel, the checks and the guard of the delete.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

struct DraftEditsTests {
    private func node(_ text: String) throws -> NodeID { try ReviewData.node(text) }

    private func draft(_ body: String = "Summary.", comments: [(String, String)]) throws
        -> DraftRead
    {
        DraftRead(
            id: try node("PRR_claude"), state: .pending, body: body,
            commit: try ReviewData.commit(), mine: true,
            comments: try comments.map {
                DraftRead.Comment(id: try node($0.0), path: "src/a.swift", line: 1, body: $0.1)
            })
    }

    private func mark() throws -> RecommendationMark {
        RecommendationMark(
            value: .comment, why: "", headSHA: try ReviewData.commit(),
            reviewID: try node("PRR_claude"), at: Rows.now)
    }

    // A page keeps each comment with its ID, takes the original line of an outdated comment,
    // and gives the cursor of the next page. Errors fail.
    @Test func aPageOfTheDraftDecodes() throws {
        let data = DraftAnswers.json([
            "data": [
                "node": [
                    "id": "PRR_claude", "state": "PENDING", "body": "Sum.",
                    "viewerDidAuthor": true, "commit": ["oid": .string(ReviewData.headHex)],
                    "comments": [
                        "pageInfo": ["hasNextPage": true, "endCursor": "c2"],
                        "nodes": [
                            [
                                "id": "PRRC_1", "path": "a", "line": .null, "originalLine": 9,
                                "startLine": .null, "originalStartLine": 7, "diffHunk": "@@",
                                "body": "One.",
                            ],
                            ["path": "b", "line": 2, "body": "No ID."],
                        ],
                    ],
                ]
            ]
        ])
        let page = try DraftRead.page(data).get()
        #expect(page.next == "c2")
        #expect(page.draft.state == .pending && page.draft.mine && page.draft.body == "Sum.")
        #expect(
            page.draft.comments
                == [
                    DraftRead.Comment(
                        id: try node("PRRC_1"), path: "a", line: 9, startLine: 7, hunk: "@@",
                        body: "One.")
                ])
        let errors = DraftAnswers.json(["errors": [["message": "Gone."]], "data": ["node": .null]])
        #expect(throws: GitHubError.refused("Gone.")) { try DraftRead.page(errors).get() }
    }

    // Each comment of the panel has its place and the end of its hunk. A saved draft text of
    // Claude with the same path and line makes a comment Claude's, once; each other comment is
    // the user's.
    @Test func theCommentsOfThePanel() throws {
        let review = try node("PRR_claude")
        let read = DraftRead(
            id: review, state: .pending, body: "", commit: nil, mine: true,
            comments: [
                .init(
                    id: try node("C1"), path: "a", line: 4, startLine: 2,
                    hunk: "@@\r\n1\r\n2\n3\r4\n5", body: "One."),
                .init(id: try node("C2"), path: "a", line: 4, body: "Two."),
                .init(id: try node("C3"), path: "b", line: nil, body: "Three."),
            ])
        let saved = DraftRecord(
            reviewID: review, pr: try ReviewData.pr(), path: "a", line: 4, body: "", at: Rows.now)
        let comments = DraftEdits.comments(read, drafts: [saved])
        #expect(comments.map(\.yours) == [false, true, true])
        #expect(comments.map(\.place) == ["a lines 2-4", "a line 4", "b"])
        #expect(comments.first?.hunk == ["2", "3", "4", "5"])
        let long = DraftEdits.lastLines(String(repeating: "x", count: 400))
        #expect(long == [String(repeating: "x", count: 300)])
    }

    // The fresh checks of the PR and of the draft.
    @Test func theFreshChecks() throws {
        let commit = try ReviewData.commit()
        let claude = PendingDraft(id: try node("PRR_claude"), body: "", commit: commit)
        var fresh = FreshPR(
            account: Rows.viewer, id: try node("PR_1"), url: "", author: "user-a",
            headSHA: commit, pending: claude)
        let mark = try mark()
        func refusal(_ fresh: FreshPR) -> DraftRefusal? {
            DraftEdits.refusal(fresh, viewer: Rows.viewer, mark: mark)
        }
        #expect(refusal(fresh) == nil)
        // New commits don't matter, as the draft stays on its own.
        fresh.headSHA = try ReviewData.commit(ReviewData.oldHex)
        #expect(refusal(fresh) == nil)
        fresh.pending?.commit = try ReviewData.commit(ReviewData.oldHex)
        #expect(refusal(fresh) == .otherCommit)
        fresh.pending = PendingDraft(id: try node("PRR_mine"), body: "", commit: commit)
        #expect(refusal(fresh) == .gone)
        fresh.author = Rows.viewer
        #expect(refusal(fresh) == .ownPR)
        var read = try draft(comments: [])
        #expect(DraftEdits.problem(read, mark: mark) == nil)
        read.truncated = true
        #expect(DraftEdits.problem(read, mark: mark) == .tooMany)
        read.state = .commented
        #expect(DraftEdits.problem(read, mark: mark) == .gone)
    }

    // The guard of the delete: only the PR of the row, and only the pending review of the mark on
    // its own commit.
    @Test func theGuardOfTheDelete() throws {
        let commit = try ReviewData.commit()
        let pr = try ReviewData.pr()
        let review = try node("PRR_claude")
        let fresh = FreshPR(
            account: Rows.viewer, id: try node("PR_1"), url: pr.webURL.absoluteString,
            author: "user-a", headSHA: commit,
            pending: PendingDraft(id: review, body: "", commit: commit))
        let click = UserClick()
        func write(_ fresh: FreshPR) throws -> GitHubWrite? {
            DraftEdits.discard(fresh, pr: pr, mark: try mark(), click: click)
        }
        #expect(try write(fresh) == .discardDraft(review: review, click: click))
        var other = fresh
        other.url = "https://github.com/Owner-A/Repo-A/pull/8"
        #expect(try write(other) == nil)
        other = fresh
        other.pending = PendingDraft(id: try node("PRR_mine"), body: "", commit: commit)
        #expect(try write(other) == nil)
        other = fresh
        other.pending?.commit = try ReviewData.commit(ReviewData.oldHex)
        #expect(try write(other) == nil)
        other.pending = nil
        #expect(try write(other) == nil)
    }

    // A delete that GitHub can have made is unknown, and a refusal of GitHub with its text says so.
    @Test func theRefusalOfEachFailure() {
        #expect(DraftEdits.failure(.timedOut) == .discardUnknown)
        #expect(DraftEdits.failure(.refused("No.")) == .discardFailed)
        #expect(DraftEdits.failure(.refused("")) == .notChanged(.refused("")))
        #expect(DraftEdits.failure(.notLoggedIn) == .notChanged(.notLoggedIn))
        #expect(DraftRefusal.discardUnknown.mayHaveChanged)
        #expect(!DraftRefusal.discardFailed.mayHaveChanged && !DraftRefusal.busy.mayHaveChanged)
    }
}
