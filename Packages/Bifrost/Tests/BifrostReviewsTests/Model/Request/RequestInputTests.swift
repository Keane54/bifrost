// The input file of a request round (docs/behaviour/reviews.md, "Request rounds"): the PR, the
// items with their comments and the trust of each, the questions and the answers, and the files.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the input file of a request round")
struct RequestInputTests {
    // asked: the questions of the state, by default a plain answered question on PRRT_1. diffs:
    // the diffs of the held changes, by commit.
    static func input(
        fullDiff: Bool = true, asked: [NodeID: Question]? = nil, diffs: [CommitID: String] = [:]
    ) throws -> RequestInput {
        let member = Rows.person("user-b")
        let thread = try Rows.thread(
            "PRRT_1", by: member, at: Rows.at(-120),
            replies: [
                try Rows.comment("c2", by: Rows.person("Viewer-A", .owner), at: Rows.at(-110)),
                try Rows.comment("c3", by: Rows.person("user-o", .none), at: Rows.at(-100)),
            ])
        let full = FullPR(
            key: try Rows.key("Owner-A/Repo-A#7"), url: "https://github.com/Owner-A/Repo-A/pull/7",
            title: "Add the cache", body: "The body.", author: Rows.viewer, headRef: "feat",
            headSHA: try Rows.commit("c"),
            threads: [
                FullThread(
                    thread: thread, isOutdated: true,
                    diffHunk: "@@ -1 +1 @@\n" + String(repeating: "h", count: 3_100),
                    viewerCanReply: true)
            ],
            comments: [
                try Rows.comment(
                    "IC_2", by: member, at: Rows.at(-60),
                    body: String(repeating: "x", count: 10_050))
            ],
            reviews: [
                try Rows.review(
                    "PRR_3", by: Rows.copilot, .commented, at: Rows.at(-90), body: "A summary.")
            ])
        let items = [
            WorkItem(id: try Rows.node("PRRT_1"), kind: .thread, since: Rows.at(-120)),
            WorkItem(id: try Rows.node("PRR_3"), kind: .reviewBody, since: Rows.at(-90)),
            WorkItem(id: try Rows.node("IC_2"), kind: .comment, since: Rows.at(-60)),
            WorkItem(id: try Rows.node("IC_gone"), kind: .comment, since: Rows.at(-50)),
        ]
        let questions = [
            try Rows.node("PRRT_1"): Question(
                text: "Keep the old name?", place: "src/a.swift line 4", at: Rows.at(-30),
                answer: "Yes, keep it.", seenUntil: Rows.at(-100))
        ]
        return RequestInput(
            full: full, items: items, questions: asked ?? questions, heldDiffs: diffs,
            round: "token-1", viewer: Rows.viewer, baseSHA: try Rows.commit("a"),
            headSHA: try Rows.commit("c"), mergeBase: try Rows.commit("b"),
            files: RequestInput.Files(
                folder: URL(filePath: "/tmp/io/7", directoryHint: .isDirectory),
                fullDiff: fullDiff))
    }

    // The file has the token of the round, the PR, and each item that the read has, in order.
    // Each comment says whether its author is trusted and whether it is the user's own (the case
    // of the login does not count); a question carries its answer.
    @Test func theFileHasTheItemsWithTheirTrustAndTheToken() throws {
        let input = try Self.input()
        let json = try #require(input.json.object)
        #expect(json["version"] == 1 && json["round"] == "token-1")
        expectEqual(json["viewer"], .string(Rows.viewer))
        expectEqual(json["canCommit"], true)
        let protected = try #require(json["protectedPaths"]?.array)
        #expect(protected.contains(".husky/") && protected.contains(".npmrc"))
        let pr = try #require(json["pr"]?.object)
        #expect(pr["key"] == "Owner-A/Repo-A#7" && pr["headRef"] == "feat")
        expectEqual(pr["headSha"], .string(String(repeating: "c", count: 40)))
        expectEqual(pr["mergeBase"], .string(String(repeating: "b", count: 40)))
        let items = try #require(json["items"]?.array?.compactMap { $0.object })
        expectEqual(items.map { $0["id"] }, ["PRRT_1", "PRR_3", "IC_2"])
        expectEqual(input.itemIDs.map(\.text), ["PRRT_1", "PRR_3", "IC_2"])
        let thread = items[0]
        #expect(thread["kind"] == "thread" && thread["path"] == "src/a.swift")
        #expect(thread["line"] == 4 && thread["outdated"] == true)
        #expect(thread["question"] == "Keep the old name?" && thread["answer"] == "Yes, keep it.")
        #expect(thread["proposal"] == .null && input.mustPropose.isEmpty)
        let comments = try #require(thread["comments"]?.array?.compactMap { $0.object })
        expectEqual(comments.map { $0["trusted"] }, [true, false, false])
        expectEqual(comments.map { $0["you"] }, [false, true, false])
        expectEqual(comments.first?["association"], "MEMBER")
        expectEqual(comments.first?["at"], "2026-11-10T10:00:00.000Z")
        // The Copilot summary that a round still lists is trusted; a top-level comment has no
        // place.
        let review = items[1]
        #expect(review["kind"] == "review-body" && review["path"] == .null)
        expectEqual(review["comments"]?.array?.first?.object?["trusted"], true)
        #expect(items[2]["kind"] == "comment" && items[2]["question"] == .null)
        let files = try #require(json["files"]?.object)
        #expect(files["result"] == "/tmp/io/7/result.json" && files["mode"] == "/tmp/io/7/mode.md")
        expectEqual(files["fullDiff"], "/tmp/io/7/full.diff")
        expectEqual(input.files.input.path(percentEncoded: false), "/tmp/io/7/input.json")
        try expectEqual(
            Self.input(fullDiff: false).json.object?["files"]?.object?["fullDiff"], .null)
        expectEqual(input.fileData.last, UInt8(ascii: "\n"))
    }

    // The input of a round in the round folder of a PR names the files of that round: each name
    // has the round ID, also the name of the input file itself.
    @Test func theInputNamesTheFilesOfItsRound() throws {
        let token = "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e"
        let round = RoundFiles(
            folder: URL(filePath: "/tmp/io/7", directoryHint: .isDirectory), token: token)
        let files = RequestInput.Files(round, fullDiff: true)
        #expect(files.input == round.input && files.result == round.result)
        let input = RequestInput(
            resumed: try Rows.key("Owner-A/Repo-A#7"), round: token,
            headSHA: try Rows.commit("c"), mergeBase: try Rows.commit("b"), itemIDs: [],
            files: files)
        let json = try #require(input.json.object?["files"]?.object)
        expectEqual(json["result"], "/tmp/io/7/result-0f8a2c1e5b7d.json")
        expectEqual(json["mode"], "/tmp/io/7/mode-0f8a2c1e5b7d.md")
        expectEqual(json["rules"], "/tmp/io/7/rules-0f8a2c1e5b7d.md")
        expectEqual(json["fullDiff"], "/tmp/io/7/full-0f8a2c1e5b7d.diff")
        expectEqual(files.input.path(percentEncoded: false), "/tmp/io/7/input-0f8a2c1e5b7d.json")
        // The own request file has one path for each PR, with no round ID.
        expectEqual(json["ownRequest"], "/tmp/io/7/own-request.json")
        #expect(RequestInput.Files(round, fullDiff: false).fullDiff == nil)
    }

    // A long comment and a long diff hunk are cut, with the marker after the kept text.
    @Test func aLongTextIsCut() throws {
        let input = try Self.input()
        let thread = try #require(input.items.first)
        expectEqual(thread.diffHunk?.hasSuffix(ReviewInput.cutMarker), true)
        expectEqual(thread.diffHunk?.utf16.count, 3_000 + ReviewInput.cutMarker.utf16.count)
        let comment = try #require(input.items.last?.comments.first?.body)
        expectEqual(comment.utf16.count, 10_000 + ReviewInput.cutMarker.utf16.count)
    }

    static let summary = "The reviewer wants the CI jobs to be read-only."
    static let diff = "diff --git a/ci.yml b/ci.yml\n+permissions: read-all\n"

    // A held change that a question holds, on the head of the input.
    static func held() throws -> HeldChange {
        HeldChange(
            owner: try Rows.node("PRRT_1"), commit: try Rows.commit("d"),
            base: try Rows.commit("c"), message: "ci: read-only jobs",
            paths: [".github/workflows/ci.yml"], stat: DiffStat(files: 1, added: 1, removed: 0))
    }

    // A proposal of the ask, with the answer when the user sent it back.
    static func proposal(_ ask: Ask, answer: String? = nil) -> Question {
        Question(
            text: summary, ask: ask, line: "It's accurate.", place: "src/a.swift line 4",
            at: Rows.at(-30), answer: answer, seenUntil: Rows.at(-100))
    }

    // A change the user sent back goes in as its proposal, with no question: its summary and line,
    // the held change's message, paths and diff, and the notes as the answer. An item with a
    // proposal of another kind carries only that kind's part, and only the answered proposal has
    // to stay one.
    @Test func anAnsweredChangeCarriesItsDiffAndTheNotes() throws {
        let held = try Self.held()
        let notes = "Keep write access on the release job."
        let edit = TicketEdit(
            key: "PTF-0808", field: .criteria, change: "drop the first criterion",
            reply: "I've dropped it.", texts: TicketTexts(current: "One\nTwo", new: "Two"))
        let input = try Self.input(
            asked: [
                try Rows.node("PRRT_1"): Self.proposal(.change(held), answer: notes),
                try Rows.node("PRR_3"): Self.proposal(.ticket(edit)),
                try Rows.node("IC_2"): Self.proposal(
                    .choices([
                        Choice(label: "Keep it", suggested: true),
                        Choice(label: "Drop it", detail: "It's slower.", suggested: false),
                    ])),
            ],
            diffs: [held.commit: Self.diff])
        expectEqual(input.mustPropose, [try Rows.node("PRRT_1")])
        let items = try #require(input.json.object?["items"]?.array?.compactMap { $0.object })
        let thread = items[0]
        #expect(thread["question"] == .null && thread["answer"] == .string(notes))
        let change = try #require(thread["proposal"]?.object)
        expectEqual(change.keys.sorted(), ["change", "kind", "proposal", "summary"])
        #expect(change["kind"] == "change" && change["summary"] == .string(Self.summary))
        expectEqual(change["proposal"], "It's accurate.")
        expectEqual(
            change["change"],
            [
                "message": "ci: read-only jobs", "paths": [".github/workflows/ci.yml"],
                "diff": .string(Self.diff), "sameAs": .null,
            ])
        let ticket = try #require(items[1]["proposal"]?.object)
        expectEqual(ticket.keys.sorted(), ["kind", "proposal", "summary", "ticket"])
        expectEqual(
            ticket["ticket"],
            [
                "key": "PTF-0808", "field": "criteria", "change": "drop the first criterion",
                "reply": "I've dropped it.", "current": "One\nTwo", "new": "Two",
            ])
        #expect(items[1]["question"] == .null && items[1]["answer"] == .null)
        let choices = try #require(items[2]["proposal"]?.object)
        expectEqual(choices["kind"], "choices")
        expectEqual(
            choices["choices"],
            [
                ["label": "Keep it", "suggested": true],
                ["label": "Drop it", "detail": "It's slower.", "suggested": false],
            ])
        // A diff Bifrost couldn't read goes in as null.
        let unread = try Self.input(
            asked: [try Rows.node("PRRT_1"): Self.proposal(.change(held), answer: notes)])
        expectEqual(unread.items.first?.proposal?.json.object?["change"]?.object?["diff"], .null)
    }

    // Two items that share one held change say so: the item whose result made it has no sameAs,
    // and the other names it, so the session can make one change for both again.
    @Test func aSharedChangeNamesTheItemThatMadeIt() throws {
        let held = try Self.held()
        let input = try Self.input(
            asked: [
                try Rows.node("PRRT_1"): Self.proposal(.change(held), answer: "Smaller."),
                try Rows.node("PRR_3"): Self.proposal(.change(held), answer: "Smaller."),
            ],
            diffs: [held.commit: Self.diff])
        let changes = input.items.compactMap { $0.proposal?.json.object?["change"]?.object }
        #expect(changes.count == 2 && changes.first?["sameAs"] == .null)
        expectEqual(changes.last?["sameAs"], "PRRT_1")
        #expect(changes.allSatisfy { $0["diff"] == .string(Self.diff) })
        expectEqual(input.mustPropose, [try Rows.node("PRRT_1"), try Rows.node("PRR_3")])
        // Once a later round gave the owner another change, the two share nothing any more.
        var moved = held
        moved.commit = try Rows.commit("e")
        let apart = try Self.input(
            asked: [
                try Rows.node("PRRT_1"): Self.proposal(.change(moved)),
                try Rows.node("PRR_3"): Self.proposal(.change(held), answer: "Smaller."),
            ])
        let last = apart.items.compactMap { $0.proposal?.json.object?["change"]?.object }.last
        expectEqual(last?["sameAs"], .null)
    }

    // A long held diff is cut at maxHeldDiff, with the marker after the kept text.
    @Test func aLongDiffIsCut() throws {
        let held = try Self.held()
        let input = try Self.input(
            asked: [try Rows.node("PRRT_1"): Self.proposal(.change(held), answer: "Redo it.")],
            diffs: [held.commit: String(repeating: "d", count: 20_050)])
        let diff = try #require(input.items.first?.proposal?.diff)
        #expect(diff.hasSuffix(ReviewInput.cutMarker))
        expectEqual(diff.utf16.count, RequestInput.maxHeldDiff + ReviewInput.cutMarker.utf16.count)
    }
}
