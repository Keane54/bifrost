import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// What a sentence of a draft may never have (docs/behaviour/daily-update.md, "The check of each
// sentence").
@Suite("the check of a sentence")
struct SentenceCheckTests {
    private let merged = piece("w", yes: [.implemented, .merged], no: [.released])

    private func passes(_ text: String, _ pieces: [Piece]) -> Bool {
        SentenceCheck.problem(sentence(text, pieces.map(\.id)), pieces: pieces) == nil
    }

    @Test(arguments: [
        "SHOP-118 is merged.", "That's merged in #91.", "See https://example.com/a.",
        "I've changed Renewals.swift.", "I've merged it with @sam.",
        String(repeating: "Renewals. ", count: 41),
    ])
    func namesAndNumbersStayOut(_ text: String) {
        #expect(!passes(text, [merged]))
    }

    // Only a short answer rests on nothing.
    @Test func anAnswerWithNoWork() {
        #expect(passes("Nothing", []))
        #expect(passes("Nothing new since my last update", []))
        #expect(!passes("I've done a lot on the new loans screen today.", []))
    }

    // The plain ones are Bifrost's own, so they pass and need no note.
    @Test func thePlainSentenceIsTrue() {
        var blocked = merged
        blocked.blockedBy = "a test account from the bank."
        var tested = merged
        tested.state = "In QA"
        // Nobody has said that it's begun.
        let unknown = Piece(
            keys: ["ticket:SHOP-7"], kind: .work, area: "area-1", what: "Renew a loan on a phone")
        var onlyATicket = unknown
        onlyATicket.state = "To do"
        let cases: [(Piece, String)] = [
            (merged, "Renew a loan on a phone - merged, not released yet."),
            (piece("w", yes: [.merged]), "Renew a loan on a phone - merged."),
            (
                piece("w", yes: [.reviewed], no: [.merged]),
                "Renew a loan on a phone - approved, not merged yet."
            ),
            (blocked, "Renew a loan on a phone - waiting for a test account from the bank."),
            (tested, "Renew a loan on a phone - merged, still being tested."),
            (piece("w", yes: [.implemented]), "Renew a loan on a phone - in progress."),
            (onlyATicket, "Renew a loan on a phone - To do on the board."),
            (unknown, "Renew a loan on a phone."),
        ]
        for (piece, text) in cases {
            expectEqual(PlainSentence.text(piece), text)
            #expect(passes(text, [piece]), "\(text)")
            let work = AreaWork(pieces: [piece], sentences: [sentence(text, [piece.id])])
            expectEqual(DraftNotes.notes(on: work, draft: text), [], "\(text)")
        }
    }
}
