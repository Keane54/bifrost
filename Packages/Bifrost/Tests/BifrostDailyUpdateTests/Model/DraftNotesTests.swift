import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The notes beside a draft (docs/behaviour/daily-update.md, "The notes").
@Suite("the notes beside a draft")
struct DraftNotesTests {
    private func work(_ pieces: [Piece], _ texts: [String]) -> AreaWork {
        AreaWork(pieces: pieces, sentences: texts.map { sentence($0, pieces.map(\.id)) })
    }

    private func notes(_ text: String, _ pieces: [Piece]) -> [String] {
        DraftNotes.notes(on: work(pieces, [text]), draft: text).map(\.text)
    }

    private var open: Piece {
        var open = piece("w", yes: [.implemented])
        for name in [FactName.merged, .released] { open.facts.set(name, Fact(.no, "PR #91")) }
        return open
    }
    private let merged = piece("w", yes: [.implemented, .merged], no: [.released])

    // Sentences from the made-up days that an earlier check refused, and there was nothing wrong
    // with any of them.
    @Test(arguments: [
        "Nothing blocked, the front desk fix just needs somebody to review it.",
        "Nothing blocked, though the message to parents has changed since it was approved.",
        "I've got a message for parents when a lesson is called off up for review as well.",
        "Yes, half of our pools have no signal and teachers there have been stuck with paper",
        "Yes, riders have been having to ring us when a bike stays stuck.",
        "The new app now does everything the old one does, and it takes cards and vouchers.",
        "Shelf labels now say the pot size, and that one's done.",
        "I've added photos to the family data export, still a draft PR.",
        "Fixed blocked users still being able to send messages.",
        "Stuck jobs in the email queue now get retried - merge to come, not live yet.",
        "People will be able to renew on their phone once it's released.",
        "Price list is now cached, so 3 of the 12 pages load in 4 seconds on version 5.",
        "It's up for review since 2 December at 09:30.",
        "Neither of these has shipped yet.",
    ])
    func ordinaryWordsGetNone(_ text: String) {
        expectEqual(notes(text, [open]), [], "\(text)")
    }

    @Test(arguments: [
        "Shipped the email queue fix this morning.", "The dock fix is live.",
        "The refund button is out, so support don't need to ask us any more.",
        "Rolled out price list caching.", "People can now pay for lessons by card.",
        "It\u{2019}s merged, and it\u{2019}s live.",
    ])
    func aReleaseThatIsNotThere(_ text: String) {
        expectEqual(notes(text, [merged]), ["It isn't in a release yet."])
        // The same words, and Bifrost can't see releases: that's no sign that they're wrong.
        expectEqual(
            notes(text, [piece("w", yes: [.merged])]), ["Release status couldn't be verified."])
        expectEqual(notes(text, [piece("w", yes: [.merged, .released])]), [])
    }

    @Test func aMergeOrAnApprovalThatIsNotThere() {
        expectEqual(notes("Sign-in is merged.", [open]), ["The PR is still open."])
        expectEqual(
            notes("Sign-in is merged.", [piece("w", no: [.merged])]), ["It isn't merged yet."])
        expectEqual(
            notes("Sign-in is approved.", [piece("w", no: [.reviewed])]),
            ["Nobody has approved it yet."])
        var changed = piece("w", no: [.reviewed])
        changed.changedSinceApproval = true
        expectEqual(notes("Sign-in is approved.", [changed]), ["It changed after it was approved."])
        // A review of somebody else's work beside the user's own.
        var review = Piece(keys: ["r"], kind: .review, area: "area-1", what: "Refund emails")
        review.yourReview = "approved"
        let both = "I'm still on vouchers, and I've approved a change."
        expectEqual(notes(both, [open, review]), [])
        review.yourReview = "commented"
        expectEqual(
            notes("I've approved the emails.", [review]), ["Your review didn't approve it."])
    }

    @Test func aPercentageFromNowhere() {
        expectEqual(
            notes("Load times are down by 80%.", [merged]), ["80% couldn't be verified."])
        var measured = merged
        measured.why = "It cuts load times by 80 percent"
        expectEqual(notes("Load times are down by 80%.", [measured]), [])
    }

    // One thing is said once, and what Bifrost can't see is said once in the whole draft.
    @Test func theSameThingIsNotSaidTwice() {
        let texts = ["Sign-in is merged.", "Sign-in is live.", "It's released and merged."]
        expectEqual(
            DraftNotes.notes(on: work([open], texts), draft: texts.joined(separator: " "))
                .map(\.text), ["The PR is still open."])
        let pieces = [piece("a", yes: [.merged]), piece("b", yes: [.merged])]
        let unseen = AreaWork(
            pieces: pieces,
            sentences: [sentence("Fines are live.", ["a"]), sentence("Loans are live.", ["b"])])
        expectEqual(DraftNotes.notes(on: unseen, draft: "Fines are live. Loans are live.").count, 1)
        // The user's own words are theirs.
        expectEqual(DraftNotes.notes(on: unseen, draft: "Something else."), [])
    }

    // A small edit doesn't change the evidence, so the note stays with the new words. It goes when
    // the claim does, and what the user adds is theirs.
    @Test func anEditKeepsTheNoteWhileItStillClaimsIt() {
        let other = sentence("Fines are in review.", ["w"])
        let work = AreaWork(
            pieces: [open], sentences: [sentence("Sign-in is merged.", ["w"]), other])
        let draft = threeHeadings.draft(work.sentences)
        func notes(_ words: String) -> [DraftNote] {
            DraftNotes.notes(
                on: work, draft: draft.replacing("Sign-in is merged.", with: words), threeHeadings)
        }
        let edited = notes("Sign-in's merged at last!")
        expectEqual(edited.map(\.text), ["The PR is still open."])
        expectEqual(edited.first?.sentence.text, "Sign-in's merged at last!")
        expectEqual(edited.first?.id, notes("Sign-in is merged.").first?.id)
        #expect(notes("Sign-in is up for review.") == [] && notes("") == [])
        expectEqual(notes("I released the poster."), [])

        // With two edited under one heading, whose words are whose isn't known.
        let both = AreaWork(
            pieces: [open, piece("m", yes: [.merged])],
            sentences: [
                sentence("Sign-in is merged.", ["w"]), sentence("Fines are merged.", ["m"]),
            ])
        let changed = "Sign-in is in review. Fines got merged."
        expectEqual(DraftNotes.notes(on: both, draft: changed), [])
    }

    // It never reaches what's copied, sent or saved, and closing it changes no text.
    @Test func aNoteIsOnlyBesideTheDraft() throws {
        let work = work([open], ["Sign-in is live."])
        func result(_ text: String) -> DailyAreaResult {
            var work = work
            work.sentences[0].text = text
            return DailyAreaResult(
                id: "area-1", moved: true, items: [], draft: threeHeadings.draft(work.sentences),
                work: work)
        }
        func notes(_ state: DailyState) throws -> [DraftNote] {
            let work = try #require(state.work["area-1"])
            return DraftNotes.notes(on: work, draft: state.areas["area-1"]?.draft ?? "")
        }
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("Sign-in is live.")], unplaced: [], at: wednesday(9, 30))
        let draft = state.areas["area-1"]?.draft
        let found = try notes(state)
        let note = try #require(found.first)
        #expect(note.text == "The PR is still open." && draft?.contains(note.text) == false)

        state.closeNote(note.id, in: "area-1")
        expectEqual(state.areas["area-1"]?.draft, draft)
        // Closed is closed: after a start of the app, a new wording and a refresh.
        let data = try JSONEncoder().encode(state)
        #expect(!String(decoding: data, as: UTF8.self).contains(note.text))
        state = try JSONDecoder().decode(DailyState.self, from: data)
        #expect(try notes(state).isEmpty)
        state.rewrite(
            0, of: "area-1", with: [sentence("Sign-in is released.", ["w"])], threeHeadings)
        #expect(try notes(state).isEmpty)
        state.apply(run: [result("Sign-in is out.")], unplaced: [], at: wednesday(9, 40))
        #expect(try notes(state).isEmpty)

        var sent = state
        sent.markSent("area-1", at: wednesday(9, 50))
        expectEqual(sent.updates.last?.text, state.areas["area-1"]?.draft)
        // Tomorrow's draft is another one.
        state.rollDay(to: "2026-11-19")
        try expectEqual(notes(state).count, 1)
    }

    // A file from before there were notes.
    @Test func anOlderFileHasNoneClosed() throws {
        let file = Data(#"{"pieces":[],"sentences":[],"newer":[]}"#.utf8)
        try expectEqual(JSONDecoder().decode(AreaWork.self, from: file), AreaWork())
    }
}
