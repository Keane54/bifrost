import BifrostReviews
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// What writing says about itself (docs/behaviour/review-window.md, "Writing").
@Suite("texts of writing")
struct WritingTextTests {
    @Test func aSuggestionHoldsItsLinesWhateverTheyAre() {
        expectEqual(WritingText.suggesting("a\nb", after: ""), "```suggestion\na\nb\n```")
        expectEqual(
            WritingText.suggesting("````md", after: "Like this:"),
            "Like this:\n`````suggestion\n````md\n`````")
    }

    @Test func thePlaceIsAFileAndItsLines() {
        let one = FindingPlace(path: "Sources/A.swift", line: 12, side: .right)
        expectEqual(WritingText.place(one), "A.swift:12")
        let old = FindingPlace(path: "Sources/A.swift", line: 12, side: .left, startLine: 9)
        expectEqual(WritingText.place(old), "A.swift:9\u{2013}12 (old)")
        expectEqual(
            WritingText.unplaced(1, tried: true), "1 comment is on a line that has changed since")
        expectEqual(
            WritingText.unplaced(2, tried: true),
            "2 comments are on lines that have changed since")
    }

    // Nobody may think that something's on its way when it isn't.
    @Test func theButtonSaysWhatIsNotSent() throws {
        var saved = SavedReview()
        expectEqual(WritingText.submit(saved, isOwn: false), "Submit review\u{2026}")
        expectEqual(WritingText.submit(saved, isOwn: true), "Submit comments\u{2026}")
        let conversation = try #require(NodeID("T1"))
        saved.draft.replies = [
            DraftReply(conversation: conversation, lastSeen: .now, text: "Yes", finished: false)
        ]
        expectEqual(
            WritingText.submit(saved, isOwn: false),
            "Submit review\u{2026} \u{00b7} 1 unfinished")
        saved.draft.replies[0].finished = true
        saved.draft.resolves = [ResolveTick(conversation: conversation, lastSeen: .now)]
        expectEqual(
            WritingText.submit(saved, isOwn: false), "Submit review\u{2026} \u{00b7} 2 not sent")
    }

    @Test func aCardIsKnownByItsID() throws {
        let ids: [WritingCardID] = [
            .note(UUID()), .conversation(try #require(NodeID("T1"))), .finding("r:1-0"),
            .refusal, .explain(UUID()),
        ]
        for id in ids { expectEqual(WritingCardID(id.text), id) }
        #expect(WritingCardID("note:x") == nil)
    }
}
