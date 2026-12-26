import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What the sheets say goes to GitHub, what stays, and why Approve is off
// (docs/behaviour/review-window.md, "Submitting").
@MainActor
@Suite("texts of the sheets")
struct SheetTextTests {
    private let head = CommitID(String(repeating: "a", count: 40))!
    private let talk = NodeID("T1")!
    private let other = NodeID("T2")!

    private func checks(_ rollup: Rollup, _ all: [(String, CheckOutcome)]) -> HeadChecks {
        HeadChecks(
            rollup: rollup,
            checks: all.map { HeadCheck(name: $0.0, outcome: $0.1, source: .app("ci")) },
            onHead: true, testMerge: .none)
    }

    private func note(
        _ text: String, _ from: Int? = nil, _ line: Int = 53, side: DiffSide = .right,
        lines: String = "one\ntwo", finished: Bool = true
    ) -> DraftNote {
        DraftNote(
            anchor: Anchor(
                commit: head, base: head,
                place: FindingPlace(
                    path: "Sources/A.swift", line: line, side: side, startLine: from),
                text: lines),
            text: text, finished: finished)
    }

    private func thread(_ id: NodeID) -> FullThread? {
        guard id == talk else { return nil }
        let said = ["user-b", "viewer-a"].enumerated().map { index, who in
            PRComment(
                id: NodeID("C\(index)")!, databaseID: index,
                author: Author(login: who, isBot: false, association: .member), body: "?",
                createdAt: Workspace.now)
        }
        return FullThread(
            thread: PRThread(
                id: id, resolved: false, path: "Sources/A.swift", line: 27, comments: said),
            isOutdated: false, diffHunk: "", viewerCanReply: true, viewerCanResolve: true)
    }

    private func going(_ draft: ReviewDraft, push: [SentFix] = []) -> [SheetText.Going] {
        SheetText.going(
            draft, push: push, branch: "topic", head: head, account: "Viewer-A", thread: thread)
    }

    // MARK: - Why Approve is off

    // Only checks that are there and passed say nothing. What isn't known is never a yes.
    @Test func approveSaysWhatItWaitsFor() {
        func wait(_ checks: HeadChecks?, hasLooked: Bool = true) -> SheetText.ApproveWait? {
            SheetText.approveWait(news: nil, checks: checks, hasLooked: hasLooked)
        }
        let passed = checks(.passed, [("lint", .passed)])
        #expect(wait(passed) == nil)
        expectEqual(wait(passed, hasLooked: false)?.place, .changes)

        let failed = wait(
            checks(.failing, [("integration-tests", .failed("FAILURE")), ("lint", .passed)]))
        expectEqual(failed?.title, "Checks must pass before approval")
        #expect(failed?.detail == "integration-tests failed" && failed?.tone == .failed)
        expectEqual(failed?.place, .checks)
        expectEqual(
            wait(checks(.failing, [("a", .failed("X")), ("b", .failed("X"))]))?.detail,
            "2 checks failed")
        expectEqual(wait(checks(.running, [("lint", .running)]))?.detail, "lint running")
        #expect(wait(HeadChecks()) != nil)
        expectEqual(wait(nil)?.detail, "The checks haven\u{2019}t been loaded")
    }

    // A new commit comes before the checks, as those are about it too.
    @Test func whatIsNewIsViewedFirst() {
        let news = FilesText.News(commit: "ccccccc", target: nil)
        let wait = SheetText.approveWait(news: news, checks: nil, hasLooked: true)
        #expect(wait?.title == news.text && wait?.place == .newChanges)
        expectEqual(wait?.button, news.button)
    }

    // MARK: - What goes and what stays

    // Nothing of the draft is on neither side, and nothing that isn't finished is among what goes.
    @Test func everyPartIsOnOneSide() {
        let (sent, open) = (note("Sent."), note("Not yet", finished: false))
        let fix = SentFix(id: other, commit: head, name: "fix: two", paths: ["a/B.swift", "C"])
        var draft = ReviewDraft()
        draft.comments = [open, sent]
        draft.replies = [
            DraftReply(conversation: talk, lastSeen: Workspace.now, text: "Yes.", finished: true),
            DraftReply(conversation: other, lastSeen: Workspace.now, text: "And", finished: false),
        ]
        draft.resolves = [talk, other].map {
            ResolveTick(conversation: $0, lastSeen: Workspace.now)
        }

        let goes = going(draft, push: [fix])
        expectEqual(goes.map(\.kind), [.push, .comment, .reply])
        #expect(goes[0].name == "fix: two" && goes[0].place == "To topic, on top of aaaaaaa")
        #expect(goes[0].note == "B.swift and 1 more file" && goes[0].part == .fix(other))
        #expect(goes[1].text == "Sent." && goes[1].part == .text(sent.id))
        // Whoever you answer, not yourself, and the tick beside a reply is a line of that reply.
        #expect(goes[2].name == "To user-b" && goes[2].place == "A.swift:27")
        expectEqual(goes[2].note, SheetText.resolves)

        let stays = SheetText.staying(draft, notes: [], findings: [], thread: thread)
        expectEqual(stays.map(\.text), ["Not yet", "And"])
        expectEqual(stays.map(\.box), [open.id, draft.replies[1].id])
    }

    @Test func aTickWithoutAReplyIsARowOfItsOwn() {
        var draft = ReviewDraft()
        draft.resolves = [ResolveTick(conversation: talk, lastSeen: Workspace.now)]
        expectEqual(going(draft).map(\.kind), [.resolve])
        expectEqual(going(draft).first?.part, .tick(talk))
    }

    @Test func aPlaceIsShort() {
        expectEqual(SheetText.place(note("", 52).anchor.place), "A.swift:52\u{2013}53")
        expectEqual(SheetText.place(note("", 53).anchor.place), "A.swift:53")
        expectEqual(SheetText.place(note("", side: .left).anchor.place), "A.swift:53, old")
    }

    // A suggestion is drawn as the change it makes, but only when all of the text can be: anything
    // else shows as it was typed, so there's nothing in it you haven't seen.
    @Test func aSuggestionIsDrawnWhenNothingIsLeftOut() {
        func drawn(_ text: String, side: DiffSide = .right) -> SheetText.Going? {
            var draft = ReviewDraft()
            draft.comments = [note(text, 52, side: side)]
            return going(draft).first
        }
        let one = drawn("Like this:\n\n```suggestion\none\n\nthree\n```")
        expectEqual(one?.text, "Like this:")
        expectEqual(
            one?.suggestion,
            SheetText.Suggestion(
                path: "Sources/A.swift", start: 52, old: ["one", "two"],
                new: ["one", "", "three"]))
        // An empty one takes the lines away.
        expectEqual(drawn("```suggestion\n```")?.suggestion?.new, [])
        // That takes the lines out, and this leaves an empty one.
        expectEqual(drawn("```suggestion\n\n```")?.suggestion?.new, [""])
        for text in [
            "```suggestion\none\n```\nAnd more.", "```suggestion\none",
            "```suggestion\na\n```\n```suggestion\nb\n```", "```swift\none\n```",
        ] {
            #expect(drawn(text)?.suggestion == nil && drawn(text)?.text == text)
        }
        #expect(drawn("```suggestion\none\n```", side: .left)?.suggestion == nil)
        expectEqual(drawn("````suggestion\n```\n````")?.suggestion?.new, ["```"])
        for part in ["`", "```suggestion\n"] {
            let text = String(repeating: part, count: 60_000 / part.count) + "x"
            #expect(threadTime { _ = drawn(text) } < .seconds(1))
        }
    }

    @Test func theFootSaysWhatIsLeft() {
        #expect(SheetText.foot(left: nil, agents: 0) == nil)
        expectEqual(
            SheetText.foot(left: "9 files remaining since your review", agents: 1),
            "9 files remaining since your review \u{00b7} 1 unedited comment from Huginn")
    }
}
