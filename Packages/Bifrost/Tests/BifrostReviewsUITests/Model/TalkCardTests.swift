import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The cards of what's been said (docs/behaviour/review-window.md, "Conversations").
@Suite("conversation cards")
struct TalkCardTests {
    private func comment(_ id: String, at: Double) throws -> PRComment {
        PRComment(
            id: try #require(NodeID(id)), databaseID: 1,
            author: Author(login: "user-b", isBot: false, association: .member), body: "Why?",
            createdAt: Date(timeIntervalSince1970: at))
    }

    private func thread(_ id: String, of review: String?, at: Double) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: false, path: "Sources/A.swift", line: 4,
                reviewID: review.flatMap(NodeID.init),
                comments: [try comment("C\(id)", at: at), try comment("D\(id)", at: at + 500)]),
            isOutdated: false, diffHunk: "", viewerCanReply: true)
    }

    private func review(
        _ id: String, _ state: ReviewState, _ body: String = "", at: Double?
    ) throws -> PRReview {
        PRReview(
            id: try #require(NodeID(id)), databaseID: 1,
            author: Author(login: "user-b", isBot: true, association: .member), state: state,
            body: body, submittedAt: at.map(Date.init(timeIntervalSince1970:)))
    }

    private func cards(
        _ threads: [FullThread], comments: [PRComment] = [], reviews: [PRReview] = []
    ) throws -> [TalkCard] {
        TalkCard.all(
            FullPR(
                key: try #require(PRKey(text: "Owner/repo#1")), author: "user-a",
                headSHA: try #require(CommitID(String(repeating: "a", count: 40))),
                threads: threads, comments: comments, reviews: reviews))
    }

    @Test func eachReviewHasWhatItStartedAndTheNewestIsFirst() throws {
        let cards = try cards(
            [
                thread("T2", of: "R1", at: 12), thread("T1", of: "R1", at: 11),
                thread("T3", of: "R2", at: 31),
            ],
            comments: [comment("G1", at: 20)],
            reviews: [
                review("R1", .changesRequested, "No", at: 10), review("R2", .approved, at: 30),
            ])
        expectEqual(cards.map(\.id), ["R2", "G1", "R1"])
        expectEqual(cards.map(\.kind), [.review(.approved), .comment, .review(.changesRequested)])
        expectEqual(cards.map { $0.talks.map(\.id) }, [["T3"], [], ["T1", "T2"]])
        #expect(cards[2].said?.text == "No" && cards[2].said?.isBot == true)
        expectEqual(cards[1].said?.isBot, false)
    }

    // Nobody says which review these are of, or the one they're of isn't there to see.
    @Test func oneWithoutAReviewIsACardOfItsOwn() throws {
        let cards = try cards(
            [
                thread("T1", of: nil, at: 5), thread("T2", of: "R9", at: 6),
                thread("T3", of: "R1", at: 7),
            ], reviews: [review("R1", .pending, "Not sent", at: 9)])
        expectEqual(cards.map(\.id), ["T3", "T2", "T1"])
        #expect(cards.allSatisfy { $0.kind == .conversation && $0.said == nil })
        expectEqual(cards.map { $0.talks.map(\.id) }, [["T3"], ["T2"], ["T1"]])
    }

    // GitHub makes a review of every answer. An approval says something without a word.
    @Test func aReviewThatSaysNothingIsLeftOut() throws {
        let reviews = try [
            review("R1", .commented, at: 1), review("R2", .commented, "<!-- a -->", at: 2),
            review("R3", .approved, at: 3), review("R4", .commented, at: 4),
            review("R5", .approved, at: nil),
        ]
        let cards = try cards([thread("T1", of: "R4", at: 4)], reviews: reviews)
        expectEqual(cards.map(\.id), ["R4", "R3"])
    }

    @Test func theCodeIsTheLastLinesWithTheirNumbers() {
        let hunk = "@@ -10,4 +12,5 @@ func a()\n one\n-two\n+three\r\n+four\n five"
        expectEqual(
            HunkLine.last(hunk, 9),
            [
                HunkLine(kind: .both, number: 12, text: "one"),
                HunkLine(kind: .removed, number: 11, text: "two"),
                HunkLine(kind: .added, number: 13, text: "three"),
                HunkLine(kind: .added, number: 14, text: "four"),
                HunkLine(kind: .both, number: 15, text: "five"),
            ])
        expectEqual(HunkLine.last(hunk).map(\.text), ["two", "three", "four", "five"])
        expectEqual(
            HunkLine.last("@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n").map(\.number),
            [1, 1])
    }

    @Test(arguments: [
        "", "@@", "one\ntwo", "@@ -a +b @@\n one", "@@ -1,2 +99999999999999999999 @@\n one",
        "@@ -1 +\(Int.max) @@\n one\n+two",
    ])
    func withoutNumbersThereIsNoCode(_ hunk: String) {
        #expect(HunkLine.last(hunk).isEmpty)
    }

    @Test func aLongLineIsCutOff() {
        let line = HunkLine.last("@@ -1 +1 @@\n+" + String(repeating: "a", count: 90_000)).first
        expectEqual(line?.text.count, HunkLine.longest)
    }

    @Test func oneOnAWholeFileHasNoCode() throws {
        var full = try thread("T1", of: nil, at: 1)
        full.diffHunk = "@@ -1 +1 @@\n+a"
        expectEqual(HunkLine.of(full).count, 1)
        full.thread.line = nil
        #expect(HunkLine.of(full).isEmpty)
        full.isOutdated = true
        expectEqual(HunkLine.of(full).count, 1)
    }

    @Test func theLinesAConversationIsAboutAreMarked() throws {
        var full = try thread("T1", of: nil, at: 1)
        full.diffHunk = "@@ -10,4 +12,5 @@\n one\n+two\n-three\n+four\n five"
        let lines = HunkLine.of(full)
        expectEqual(HunkLine.marked(by: full, in: lines), 1)
        // The one that's gone is in between. A push has moved the lines since.
        (full.side, full.thread.line, full.startLine) = (.right, 40, 38)
        expectEqual(HunkLine.marked(by: full, in: lines), 4)
        full.startLine = 39
        expectEqual(HunkLine.marked(by: full, in: lines), 2)
        full.startLine = 2
        expectEqual(HunkLine.marked(by: full, in: lines), 4)
        full.isOutdated = true
        expectEqual(HunkLine.marked(by: full, in: lines), 1)
    }

    // Of a fix the first change is there, and of a finding its own lines, with the new ones marked
    // once the file has been read.
    @Test func aFixAndAFindingHaveTheirLines() throws {
        let diff = try #require(
            FileDiff(
                old: ["one", "two", "five"], new: ["one", "three", "four", "five"],
                changes: [LineChange(old: 2..<3, new: 2..<4)]))
        expectEqual(
            HunkLine.first(of: diff),
            [
                HunkLine(kind: .both, number: 1, text: "one"),
                HunkLine(kind: .removed, number: 2, text: "two"),
                HunkLine(kind: .added, number: 2, text: "three"),
                HunkLine(kind: .added, number: 3, text: "four"),
            ])
        expectEqual(HunkLine.first(of: diff, 2).map(\.text), ["one", "two"])
        let place = FindingPlace(path: "a.txt", line: 4, side: .right, startLine: 3)
        expectEqual(HunkLine.of(place, "four\nfive", in: nil).map(\.kind), [.both, .both])
        expectEqual(
            HunkLine.of(place, "four\nfive", in: diff),
            [
                HunkLine(kind: .added, number: 3, text: "four"),
                HunkLine(kind: .both, number: 4, text: "five"),
            ])
    }

    @Test func theInitialsOfAName() {
        #expect(PRText.initials("payments-dev") == "PD" && PRText.initials("joanne") == "JO")
        #expect(PRText.initials("a") == "A" && PRText.initials("-") == "-")
        #expect(PRText.initials("one-two-three[bot]") == "OT" && PRText.initials("").isEmpty)
    }
}
