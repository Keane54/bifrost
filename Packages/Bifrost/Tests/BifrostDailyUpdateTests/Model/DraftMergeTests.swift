import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The draft as text, and what a refresh does to one that the user changed
// (docs/behaviour/daily-update.md, "A refresh after an edit").
@Suite("the draft and a refresh")
struct DraftMergeTests {
    private let old = AreaWork(
        pieces: [
            piece("a", yes: [.implemented], no: [.merged, .released]),
            piece("b", "Reminders", yes: [.implemented], no: [.merged, .released]),
        ],
        sentences: [
            sentence("Renewals are up.", ["a"]), sentence("I've added reminders.", ["b"]),
            sentence("Nothing", heading: 1, id: "n1"), sentence("Nothing", heading: 2, id: "n2"),
        ])

    private func merge(_ new: AreaWork, _ draft: String) -> (draft: String, work: AreaWork) {
        DraftMerge.merge(new, into: old, draft: draft, threeHeadings)
    }

    @Test func theFormatKeepsItsOwnWords() {
        expectEqual(
            threeHeadings.headings, ["What's moved", "What's blocked or at risk?", "What's next"])
        expectEqual(
            threeHeadings.draft(old.sentences),
            """
            **Todays update**

            **What's moved**
            Renewals are up. I've added reminders.

            **What's blocked or at risk?**
            Nothing

            **What's next**
            Nothing
            """)
        expectEqual(DraftTemplate("").headings, [""])
        // A format with no title loses none of its headings.
        expectEqual(
            DraftTemplate("**Yesterday**\n**Today**\n**Blockers**").headings,
            ["Yesterday", "Today", "Blockers"])
        for standard in [DailySettings.defaultTemplate, DailySettings.olderTemplate] {
            expectEqual(DraftTemplate(standard).headings.count, 3)
            let untitled = standard.split(separator: "\n").dropFirst().joined(separator: "\n")
            expectEqual(DraftTemplate(untitled).headings, DraftTemplate(standard).headings)
        }
        // A quiet day answers each of the headings.
        let quiet = DraftBuilder.quiet(DraftTemplate(DailySettings.defaultTemplate).headings)
        expectEqual(
            quiet.map(\.text), ["Nothing new since my last update", "Nothing", "Not much today"])
        expectEqual(DraftTemplate("# Payments\n## Done\n## Next").headings, ["Done", "Next"])
        expectEqual(DraftTemplate("").draft([sentence("Done.")]).trimmed(), "Done.")
        let item = DraftSentence(id: "1", heading: 0, isItem: true, text: "One.", work: [])
        expectEqual(
            DraftTemplate("Moved:\n- ...\n\nThanks!").draft([item]),
            "Moved:\n- One.\n\nThanks!")
    }

    // One sentence is changed, the others have newer facts, and a third thing is new.
    @Test func aRefreshKeepsEverySentenceITouched() throws {
        let draft = threeHeadings.draft(old.sentences)
            .replacing("Renewals are up.", with: "Renewals are up, and I'm chuffed with them.")
        let new = AreaWork(
            pieces: [
                piece("a", yes: [.implemented, .merged], no: [.released]),
                piece("b", "Reminders", yes: [.implemented, .merged], no: [.released]),
                piece("c", "Fines", yes: [.implemented, .merged]),
            ],
            sentences: [
                sentence("Renewals are merged.", ["a"]), sentence("Reminders are merged.", ["b"]),
                sentence("Fines are merged.", ["c"]), sentence("Nothing", heading: 1),
                sentence("Nothing", heading: 2),
            ])
        let merged = merge(new, draft)
        let line =
            "Renewals are up, and I'm chuffed with them. Reminders are merged. Fines are merged.\n"
        #expect(merged.draft.contains(line))
        // The newer one is offered and not used.
        expectEqual(merged.work.newer.map(\.sentence.text), ["Renewals are merged."])
        #expect(!merged.draft.contains("Renewals are merged."))
        expectEqual(merged.draft.ranges(of: "Nothing").count, 2)
    }

    @Test func aDeletedSentenceStaysDeleted() {
        var draft = DraftText(threeHeadings.draft(old.sentences), threeHeadings)
        draft.remove(old.sentences[0])
        let new = AreaWork(
            pieces: old.pieces,
            sentences: [
                sentence("Renewals are ready to look at.", ["a"]),
                sentence("Reminders are in.", ["b"]), sentence("Nothing", heading: 1),
                sentence("Nothing", heading: 2),
            ])
        let merged = merge(new, draft.text)
        #expect(!merged.draft.contains("Renewals"))
        #expect(merged.draft.contains("**What's moved**\nReminders are in.\n"))
        #expect(merged.work.newer.isEmpty)
    }

    // The new draft has nothing about something that was said. It keeps its words, and it's marked
    // when there's news about its work.
    @Test func whatHasMovedOnIsMarked() {
        let base = AreaWork(
            pieces: [piece("a", no: [.merged])],
            sentences: [sentence("Renewals aren't merged yet.", ["a"])])
        let new = AreaWork(pieces: [piece("a", yes: [.merged], no: [.released])])
        let merged = DraftMerge.merge(
            new, into: base, draft: "My own.\n" + threeHeadings.draft(base.sentences),
            threeHeadings)
        expectEqual(merged.draft, "My own.\n" + threeHeadings.draft(base.sentences))
        expectEqual(merged.work.sentences.first?.needsCheck, true)
        let same = DraftMerge.merge(
            AreaWork(pieces: base.pieces), into: base, draft: threeHeadings.draft(base.sentences),
            threeHeadings)
        expectEqual(same.work.sentences.first?.needsCheck, false)
    }

    // "Nothing" is there twice, and "Yes" is inside "Yesterday".
    @Test func aSentenceIsFoundUnderItsOwnHeading() {
        var draft = DraftText(threeHeadings.draft(old.sentences), threeHeadings)
        draft.replace(old.sentences[3], with: "The texts")
        #expect(draft.text.hasSuffix("risk?**\nNothing\n\n**What's next**\nThe texts"))
        #expect(!draft.has(old.sentences[3]) && draft.has(old.sentences[2]))
        #expect(!DraftText("Yesterday was long.", DraftTemplate("")).has(sentence("Yes")))
    }
}

// What the user does with the pieces beside the draft (docs/behaviour/daily-update.md, "The
// evidence").
@Suite("the work behind a draft")
struct DailyStateWorkTests {
    private func state() -> DailyState {
        let sentences = [
            sentence("Renewals and reminders are in.", ["a", "b"]),
            sentence("Fines are in.", ["c"]), sentence("Nothing", heading: 1, id: "n1"),
            sentence("Nothing", heading: 2, id: "n2"),
        ]
        let pieces = [
            piece("a", yes: [.merged]), piece("b", "Reminders", yes: [.merged]),
            piece("c", "Fines", yes: [.merged]), piece("d", "A tidy-up", yes: [.merged]),
        ]
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [
                DailyAreaResult(
                    id: "area-1", moved: true, items: [], draft: threeHeadings.draft(sentences),
                    work: AreaWork(pieces: pieces, sentences: sentences))
            ], unplaced: [], at: wednesday(9, 30), readTo: wednesday(9, 30),
            template: threeHeadings)
        return state
    }

    private func draft(_ state: DailyState) -> String { state.areas["area-1"]?.draft ?? "" }

    @Test func leavingOutTakesOnlyThatWorkOut() {
        var state = state()
        state.leaveOut("c", of: "area-1", at: wednesday(9, 40), threeHeadings)
        #expect(!draft(state).contains("Fines"))
        state.leaveOut("a", of: "area-1", at: wednesday(9, 40), threeHeadings)
        // The other half of the sentence is still true.
        #expect(draft(state).contains("**What's moved**\nReminders - merged.\n"))
        state.leaveOut("b", of: "area-1", at: wednesday(9, 40), threeHeadings)
        #expect(draft(state).contains("**What's moved**\nNothing\n"))
        expectEqual(state.leftOut, ["c", "a", "b"])
        expectEqual(state.work["area-1"]?.unused.map(\.id), ["a", "b", "c", "d"])
    }

    // The answer about the goal goes by what's still in the draft.
    @Test(arguments: [["a", "b"], []])
    func theLastWorkTakesTheYesWithIt(work: [String]) {
        let format = DraftTemplate(DailySettings.defaultTemplate)
        let sentences = [
            sentence("Renewals are in.", ["a"]), sentence("Reminders are in.", ["b"]),
            sentence("Nothing", heading: 1), sentence("Yes", work, heading: 2),
        ]
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [
                DailyAreaResult(
                    id: "area-1", moved: true, items: [], draft: format.draft(sentences),
                    work: AreaWork(
                        pieces: [piece("a", yes: [.merged]), piece("b", yes: [.merged])],
                        sentences: sentences))
            ], unplaced: [], at: wednesday(9, 30), readTo: wednesday(9, 30), template: format)
        state.leaveOut("a", of: "area-1", at: wednesday(9, 40), format)
        #expect(draft(state).hasSuffix("outcome?**\nYes"))
        state.leaveOut("b", of: "area-1", at: wednesday(9, 40), format)
        #expect(draft(state).hasSuffix("outcome?**\nNot much today"))
    }

    // The format has two headings now, and the draft is still from when it had three.
    @Test(arguments: [["a", "b"], []])
    func leaveOutWorksOnADraftOfALongerFormat(work: [String]) {
        let headings = ["**What's moved**", "**What's blocked?**", "**Does it bring us closer?**"]
        let format = DraftTemplate(headings.joined(separator: "\n"))
        let shorter = DraftTemplate(headings.dropLast().joined(separator: "\n"))
        let sentences = [
            sentence("Renewals are in.", ["a"]), sentence("Reminders are in.", ["b"]),
            sentence("Nothing", heading: 1), sentence("Yes", work, heading: 2),
        ]
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [
                DailyAreaResult(
                    id: "area-1", moved: true, items: [], draft: format.draft(sentences),
                    work: AreaWork(
                        pieces: [piece("a", yes: [.merged]), piece("b", yes: [.merged])],
                        sentences: sentences))
            ], unplaced: [], at: wednesday(9, 30), readTo: wednesday(9, 30), template: format)
        state.leaveOut("a", of: "area-1", at: wednesday(9, 40), shorter)
        state.leaveOut("b", of: "area-1", at: wednesday(9, 40), shorter)
        #expect(!draft(state).contains("are in.") && !draft(state).contains("Yes"))
        expectEqual(state.leftOut, ["a", "b"])
    }

    // It waits for something new, and Add puts it back at once.
    @Test func whatIsLeftOutIsRemembered() {
        var state = state()
        let before = state
        state.leaveOut("c", of: "area-1", at: wednesday(9, 40), threeHeadings)
        #expect(state.covered.map(\.piece.id) == ["c"] && state.covered.first?.told == false)
        var sent = state
        sent.markSent("area-1", at: wednesday(9, 50))
        sent.rollDay(to: "2026-11-19")
        #expect(sent.leftOut.isEmpty && sent.covered.contains { $0.piece.id == "c" && !$0.told })
        state.add("c", to: "area-1", threeHeadings)
        #expect(state.covered == before.covered && state.leftOut.isEmpty)
        #expect(draft(state).contains("Fines - merged."))
    }

    @Test func addingAndTypingNeedNoAgent() {
        var state = state()
        state.add("d", to: "area-1", threeHeadings)
        #expect(draft(state).contains("Fines are in. A tidy-up - merged.\n"))
        state.note("Showed the  new page\nto the council", in: "area-1", threeHeadings)
        #expect(draft(state).contains("merged. Showed the new page to the council\n"))
        expectEqual(state.notes.count, 1)
        // The note goes once it's sent.
        state.markSent("area-1", at: wednesday(9, 50))
        #expect(state.notes.isEmpty)
        state.undoSent("area-1")
        expectEqual(state.notes.count, 1)
    }

    // Whatever the agent says about the note doesn't replace the user's words. Neither a refresh
    // nor another length changes a letter of them.
    @Test func aTypedNoteStaysWordForWord() throws {
        var state = state()
        let typed = "Showed SHOP-7 to the council, see https://example.com/a. "
            + String(repeating: "They liked it a lot. ", count: 20).trimmed()
        state.note(typed, in: "area-1", threeHeadings)
        #expect(draft(state).contains(typed))
        let note = try #require(state.notes.first)
        let next = [
            sentence("Renewals and reminders are merged.", ["a", "b"]),
            sentence("I showed it to the council.", [note.id]),
            sentence("Fines are merged, and the council saw a new thing.", ["c", note.id]),
            sentence("Nothing", heading: 1), sentence("Nothing", heading: 2),
        ]
        let new = AreaWork(pieces: state.work["area-1"]?.pieces ?? [], sentences: next)
        let run = DailyAreaResult(
            id: "area-1", moved: true, items: [], draft: threeHeadings.draft(next), work: new)
        for isRefresh in [true, false] {
            var state = state
            if isRefresh {
                state.apply(run: [run], unplaced: [], at: wednesday(9, 45), template: threeHeadings)
            } else {
                state.resize("area-1", to: new, threeHeadings)
            }
            #expect(draft(state).contains("Renewals and reminders are merged. Fines - merged."))
            #expect(draft(state).contains(typed) && !draft(state).contains("I showed it"))
            #expect(!draft(state).contains("new thing"))
            expectEqual(state.work["area-1"]?.newer, [])
        }
        // Out and in again, it's still what was typed.
        state.leaveOut(note.id, of: "area-1", at: wednesday(9, 50), threeHeadings)
        #expect(!draft(state).contains("council") && state.notes == [note])
        // Neither a send nor a new day takes it away or puts it back.
        var later = state
        later.markSent("area-1", at: wednesday(9, 55))
        later.rollDay(to: "2026-11-19")
        #expect(later.notes == [note] && later.leftOut == [note.id])
        state.add(note.id, to: "area-1", threeHeadings)
        #expect(draft(state).contains(typed) && state.notes.count == 1)
    }

    // The user changed one sentence and wrote another next to it. Taking the newer one leaves both,
    // as nobody can say which it was.
    @Test func useItTakesNoSentenceTooMany() throws {
        var state = state()
        let mine = draft(state)
            .replacing("Fines are in.", with: "I did the fines. Ask me about them!")
        state.editDraft("area-1", text: mine)
        let next = [
            sentence("Renewals and reminders are in.", ["a", "b"]),
            sentence("Fines are merged.", ["c"]), sentence("Nothing", heading: 1),
            sentence("Nothing", heading: 2),
        ]
        let run = DailyAreaResult(
            id: "area-1", moved: true, items: [], draft: threeHeadings.draft(next),
            work: AreaWork(pieces: state.work["area-1"]?.pieces ?? [], sentences: next))
        state.apply(run: [run], unplaced: [], at: wednesday(9, 45), template: threeHeadings)
        let offer = try #require(state.work["area-1"]?.newer.first)
        state.useNewer(offer.id, in: "area-1", threeHeadings)
        #expect(
            draft(state).contains("I did the fines. Ask me about them! Fines are merged.\n"))
    }

    @Test func newerFactsAreOfferedNotApplied() throws {
        for use in [true, false] {
            var state = state()
            let mine = draft(state).replacing("Fines are in.", with: "I did the fines.")
            state.editDraft("area-1", text: mine)
            let next = [
                sentence("Renewals and reminders are in.", ["a", "b"]),
                sentence("Fines are merged.", ["c"]), sentence("Nothing", heading: 1),
                sentence("Nothing", heading: 2),
            ]
            let pieces = state.work["area-1"]?.pieces ?? []
            let run = DailyAreaResult(
                id: "area-1", moved: true, items: [], draft: threeHeadings.draft(next),
                work: AreaWork(pieces: pieces, sentences: next))
            state.apply(run: [run], unplaced: [], at: wednesday(9, 45), template: threeHeadings)
            expectEqual(draft(state), mine)
            let offer = try #require(state.work["area-1"]?.newer.first)
            if use {
                state.useNewer(offer.id, in: "area-1", threeHeadings)
                expectEqual(
                    draft(state), mine.replacing("I did the fines.", with: "Fines are merged."))
            } else {
                state.keepOwn(offer.id, in: "area-1")
                expectEqual(draft(state), mine)
            }
            expectEqual(state.work["area-1"]?.newer, [])
            // The same words aren't offered twice.
            state.apply(run: [run], unplaced: [], at: wednesday(9, 46), template: threeHeadings)
            expectEqual(state.work["area-1"]?.newer, [])
        }
    }

    // What was in the update is told, and what was only listed isn't.
    @Test func aSendRemembersWhatItTold() {
        var state = state()
        state.markSent("area-1", at: wednesday(9, 50))
        expectEqual(state.covered.filter(\.told).map(\.piece.id), ["a", "b", "c"])
        expectEqual(state.covered.filter { !$0.told }.map(\.piece.id), ["d"])
        state.undoSent("area-1")
        #expect(state.covered.isEmpty)
    }

    @Test func theFileKeepsTheWork() throws {
        var state = state()
        state.leaveOut("c", of: "area-1", at: wednesday(9, 40), threeHeadings)
        state.note("Showed the new page", in: "area-1", threeHeadings)
        state.isLonger = true
        state.refusedAgent = "2.1.318"
        state.day = DayWork()
        let data = try JSONEncoder().encode(state)
        try expectEqual(JSONDecoder().decode(DailyState.self, from: data), state)
    }
}
