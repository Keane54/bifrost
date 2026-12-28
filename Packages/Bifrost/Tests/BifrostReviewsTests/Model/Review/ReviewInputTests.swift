// The input file of a review round (docs/behaviour/reviews.md, "Review rounds", and
// skills/bifrost-review/bifrost-mode.md, "The input file").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias D = ReviewData

@Suite("the input file of a review round", .testTimeLimit)
struct ReviewInputTests {
    private func context(threads: [ViewerThread] = []) throws -> ReviewContext {
        var context = ReviewContext(
            pr: try D.pr(), url: "https://github.com/Owner-A/Repo-A/pull/7", title: "Retry",
            body: "This adds a retry.", author: "user-d", baseRef: "main", headRef: "feat/retry",
            headSHA: try D.commit())
        context.reviews = [
            ViewerReview(
                state: .changesRequested, body: "Please add a test.",
                submittedAt: Date(timeIntervalSince1970: 1_794_312_000),
                url: "https://github.com/Owner-A/Repo-A/pull/7#pullrequestreview-3",
                commit: try D.commit(D.oldHex)),
            ViewerReview(state: .commented, body: "  ", commit: try D.commit(D.oldHex)),
        ]
        context.threads = threads
        return context
    }

    // A re-review names the commit of the last review and the diff since it, and lists the
    // earlier threads and summaries of the user. A missing value is null.
    @Test func aReReviewHoldsTheBaselineAndTheEarlierPoints() throws {
        let thread = ViewerThread(
            path: "src/a.swift", line: nil, isResolved: true, isOutdated: false,
            url: "https://github.com/Owner-A/Repo-A/pull/7#discussion_r1",
            comments: [ViewerThread.Comment(author: "user-v", body: "Why?")])
        let folder = URL(filePath: "/io/7", directoryHint: .isDirectory)
        let input = ReviewInput(
            context: try context(threads: [thread]), round: "t-1", viewer: "user-v",
            baseSHA: try D.commit(D.baseHex), mergeBase: try D.commit(D.baseHex),
            baseline: Baseline(kind: .reReview, since: try D.commit(D.oldHex)),
            files: ReviewInput.Files(folder: folder, reReview: true), diff: D.diff)
        let json = input.json
        expectEqual(json.object?["version"], 1)
        expectEqual(json.object?["round"], "t-1")
        expectEqual(json.object?["viewer"], "user-v")
        let pr = try #require(json.object?["pr"]?.object)
        expectEqual(pr["key"], "Owner-A/Repo-A#7")
        expectEqual(pr["headSha"], .string(D.headHex))
        expectEqual(pr["mergeBase"], .string(D.baseHex))
        let review = try #require(json.object?["review"]?.object)
        expectEqual(review["kind"], "re-review")
        expectEqual(review["since"], .string(D.oldHex))
        expectEqual(review["note"], .null)
        expectEqual(
            review["lastReview"]?.object?["submittedAt"], "2026-11-10T12:00:00.000Z")
        expectEqual(json.object?["changedFiles"], ["src/a.swift", "img/logo.png"])
        let earlier = try #require(json.object?["earlier"]?.object)
        expectEqual(earlier["threads"]?.array?.first?.object?["line"], .null)
        // Only a real review with text is an earlier summary.
        expectEqual(earlier["summaries"]?.array?.count, 1)
        let files = try #require(json.object?["files"]?.object)
        expectEqual(files["sinceDiff"], "/io/7/since.diff")
        expectEqual(files["result"], "/io/7/result.json")
        expectEqual(input.files.input.path(percentEncoded: false), "/io/7/input.json")
    }

    // What an agent found before goes along with a first review of yours too. A part of the place
    // that isn't there is null.
    @Test func whatWasFoundBeforeGoesAlong() throws {
        let commit = try D.commit(D.oldHex)
        func item(_ id: String, _ state: EarlierFinding.State, _ finding: Finding) -> EarlierFinding
        {
            EarlierFinding(id: id, state: state, finding: finding, commit: commit)
        }
        let input = ReviewInput(
            context: try context(), round: D.token, viewer: "user-v",
            baseSHA: try D.commit(D.baseHex), mergeBase: try D.commit(D.baseHex),
            baseline: Baseline(kind: .first),
            earlierFindings: [
                item("a", .open, D.finding(.bug, line: 12, startLine: 11, body: "One.")),
                item("b", .dismissed, D.finding(.nit, line: 12, side: .left, body: "Two.")),
                item("c", .sent, D.finding(.minor, body: "Three.")),
            ],
            rules: [
                ReviewRule(
                    id: "r-1", text: "Names can be short.", finding: "a", title: "One", number: 6)
            ],
            files: ReviewInput.Files(
                folder: URL(filePath: "/io/7", directoryHint: .isDirectory), reReview: false),
            diff: D.diff)
        expectEqual(
            input.json.object?["earlier"]?.object?["findings"],
            [
                [
                    "id": "a", "state": "open", "kind": "bug", "path": "src/a.swift",
                    "startLine": 11, "line": 12, "side": "RIGHT", "commit": .string(D.oldHex),
                    "body": "One.",
                ],
                [
                    "id": "b", "state": "dismissed", "kind": "nit", "path": "src/a.swift",
                    "startLine": .null, "line": 12, "side": "LEFT", "commit": .string(D.oldHex),
                    "body": "Two.",
                ],
                [
                    "id": "c", "state": "sent", "kind": "minor", "path": .null,
                    "startLine": .null, "line": .null, "side": .null,
                    "commit": .string(D.oldHex), "body": "Three.",
                ],
            ])
        expectEqual(
            input.json.object?["rules"], [["id": "r-1", "text": "Names can be short."]])
    }

    // A first review lists no earlier points and has no diff since a baseline.
    @Test func aFirstReviewHasNoEarlierPoints() throws {
        let input = ReviewInput(
            context: try context(), round: D.token, viewer: "user-v",
            baseSHA: try D.commit(D.baseHex),
            mergeBase: try D.commit(D.baseHex), baseline: Baseline(kind: .first),
            files: ReviewInput.Files(
                folder: URL(filePath: "/io/7", directoryHint: .isDirectory), reReview: false),
            diff: D.diff)
        let earlier = try #require(input.json.object?["earlier"]?.object)
        expectEqual(earlier["threads"], [])
        #expect(earlier["summaries"] == [] && earlier["findings"] == [])
        expectEqual(input.json.object?["checks"], [])
        expectEqual(input.json.object?["files"]?.object?["sinceDiff"], .null)
        expectEqual(input.json.object?["review"]?.object?["since"], .null)
    }

    // The issues that the PR closes go in pr.linkedIssues, each body cut with the marker. No
    // issue gives an empty list.
    @Test func theLinkedIssuesHaveCutBodies() throws {
        var withIssue = try context()
        withIssue.linkedIssues = [
            LinkedIssue(
                number: 4, repo: "o/r", title: "Retry",
                body: String(repeating: "a", count: ReviewInput.maxIssueBody + 5),
                url: "https://x/4")
        ]
        func input(_ context: ReviewContext) throws -> ReviewInput {
            ReviewInput(
                context: context, round: D.token, viewer: "user-v",
                baseSHA: try D.commit(D.baseHex), mergeBase: try D.commit(D.baseHex),
                baseline: Baseline(kind: .first),
                files: ReviewInput.Files(
                    folder: URL(filePath: "/io/7", directoryHint: .isDirectory), reReview: false),
                diff: D.diff)
        }
        let issues = try #require(
            try input(withIssue).json.object?["pr"]?.object?["linkedIssues"]?.array)
        let issue = try #require(issues.first?.object)
        #expect(issues.count == 1 && issue["number"] == 4 && issue["repo"] == "o/r")
        #expect(issue["title"] == "Retry" && issue["url"] == "https://x/4")
        expectEqual(
            issue["body"],
            .string(
                String(repeating: "a", count: ReviewInput.maxIssueBody)
                    + ReviewInput.cutMarker))
        try expectEqual(input(context()).json.object?["pr"]?.object?["linkedIssues"], [])
    }

    // A long text is cut at a whole character, with the marker of the mode file.
    @Test func aLongTextIsCutWithTheMarker() {
        expectEqual(ReviewInput.cut("short", 10), "short")
        let cut = ReviewInput.cut("ab\u{1F600}cd", 3)
        expectEqual(cut, "ab" + ReviewInput.cutMarker)
    }
}
