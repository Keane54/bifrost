import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The changes of the day state (docs/behaviour/daily-update.md, "The state of the day").
@Suite("the Daily update state", .testTimeLimit)
struct DailyStateTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    private func result(_ id: String, _ draft: String, moved: Bool = true) -> DailyAreaResult {
        DailyAreaResult(
            id: id, moved: moved, items: [DailyItem(kind: .ticket, id: "T-1", title: "A")],
            draft: draft)
    }

    @Test func aRunKeepsAChangedDraftAndOffersTheNewOne() {
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "first")], unplaced: [], at: now)
        expectEqual(state.areas["a"]?.draft, "first")
        expectEqual(state.areas["a"]?.edited, false)
        // A draft that the user did not change is replaced.
        state.apply(run: [result("a", "second")], unplaced: [], at: now)
        expectEqual(state.areas["a"]?.draft, "second")
        #expect(state.areas["a"]?.pending == nil)
        // A draft that the user changed stays, and the new draft waits beside it.
        state.editDraft("a", text: "mine")
        state.apply(run: [result("a", "third")], unplaced: [], at: now)
        expectEqual(state.areas["a"]?.draft, "mine")
        expectEqual(state.areas["a"]?.edited, true)
        expectEqual(state.areas["a"]?.pending, "third")
        // The same text as the changed draft gives no pending draft.
        state.apply(run: [result("a", "mine")], unplaced: [], at: now)
        #expect(state.areas["a"]?.pending == nil)
        expectEqual(state.areas["a"]?.edited, true)
        // The user takes the pending draft, or keeps their own.
        state.apply(run: [result("a", "fourth")], unplaced: [], at: now)
        state.keepMine("a")
        #expect(state.areas["a"]?.pending == nil)
        expectEqual(state.areas["a"]?.draft, "mine")
        state.apply(run: [result("a", "fifth")], unplaced: [], at: now)
        state.usePending("a")
        expectEqual(state.areas["a"]?.draft, "fifth")
        expectEqual(state.areas["a"]?.edited, false)
        #expect(state.areas["a"]?.pending == nil)
        expectEqual(state.lastRun, DailyRun(at: now, ok: true))
    }

    @Test func redoReplacesItsOwnTabOnly() {
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "a1"), result("b", "b1")], unplaced: [], at: now)
        state.editDraft("a", text: "a mine")
        state.editDraft("b", text: "b mine")
        state.redo(result("a", "a2"), since: now)
        expectEqual(state.areas["a"]?.draft, "a2")
        expectEqual(state.areas["a"]?.edited, false)
        expectEqual(state.areas["a"]?.since, now)
        expectEqual(state.areas["b"]?.draft, "b mine")
        expectEqual(state.areas["b"]?.edited, true)
    }

    @Test func aNewDayGivesFreshMarks() {
        var state = DailyState(marks: .fresh("2026-11-17"))
        state.apply(run: [result("a", "one")], unplaced: [], at: now)
        state.editDraft("a", text: "mine")
        state.apply(run: [result("a", "two")], unplaced: [], at: now)
        state.markSent("a", at: now)
        state.marks.show(.first)
        state.marks.show(.second)
        state.setSkipped(true)
        state.rollDay(to: "2026-11-17")
        #expect(state.marks.skipped)
        state.rollDay(to: "2026-11-18")
        expectEqual(state.marks, .fresh("2026-11-18"))
        #expect(state.areas["a"]?.pending == nil)
        expectEqual(state.areas["a"]?.edited, false)
        expectEqual(state.areas["a"]?.draft, "mine")
        // The last send stays for the next period.
        expectEqual(state.lastSent["a"], now)
        // The run of the new day replaces the draft that the user changed on the day before.
        state.apply(run: [result("a", "three")], unplaced: [], at: now)
        expectEqual(state.areas["a"]?.draft, "three")
    }

    @Test func markSentAndUndo() {
        let earlier = now.addingTimeInterval(-86400)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.markSent("a", at: earlier)
        state.markSent("a", at: now)
        expectEqual(state.lastSent["a"], now)
        expectEqual(state.prevSent["a"], earlier)
        expectEqual(state.marks.sent["a"], now)
        state.undoSent("a")
        expectEqual(state.lastSent["a"], earlier)
        #expect(state.prevSent["a"] == nil)
        #expect(state.marks.sent["a"] == nil)
        // The first send, undone, leaves no last send.
        var first = DailyState(marks: .fresh("2026-11-18"))
        first.markSent("b", at: now)
        first.undoSent("b")
        #expect(first.lastSent["b"] == nil)
        #expect(first.marks.sent.isEmpty)
    }

    // The draft read up to 09:30 and was sent at 09:55. The next one starts at 09:30, or a merge at
    // 09:40 would be in neither.
    @Test func theNextPeriodStartsWhereTheSentDraftStoppedReading() throws {
        let read = now
        let sent = now.addingTimeInterval(1500)
        var state = DailyState(marks: .fresh("2026-11-18"))
        #expect(state.start(of: "a") == nil)
        state.apply(run: [result("a", "one")], unplaced: [], at: read, readTo: read)
        state.markSent("a", at: sent)
        expectEqual(state.start(of: "a"), read)
        expectEqual(state.lastSent["a"], sent)
        expectEqual(state.updates, [SentUpdate(area: "a", at: sent, text: "one")])
        let saved = try JSONDecoder().decode(
            DailyState.self, from: JSONEncoder().encode(state))
        #expect(saved.start(of: "a") == read && saved.updates == state.updates)
        // An older Bifrost only knows lastSent, so its send counts by itself.
        var older = saved
        older.lastSent["a"] = sent.addingTimeInterval(86400)
        expectEqual(older.start(of: "a"), sent.addingTimeInterval(86400))
        // An Undo and the send before it.
        let next = sent.addingTimeInterval(86400)
        state.apply(run: [], unplaced: [], at: next)
        state.markSent("a", at: next)
        state.undoSent("a")
        #expect(state.start(of: "a") == read && state.updates.count == 1)
    }

    // The user's own text covers what they had read. A newer draft that waits beside it only
    // counts once they take it.
    @Test func aDraftThatWaitsDoesNotMoveTheStart() {
        let later = now.addingTimeInterval(600)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "one")], unplaced: [], at: now, readTo: now)
        state.editDraft("a", text: "mine")
        state.apply(run: [result("a", "two")], unplaced: [], at: later, readTo: later)
        expectEqual(state.readTo["a"], now)
        var taken = state
        taken.usePending("a")
        expectEqual(taken.readTo["a"], later)
        state.keepMine("a")
        #expect(state.readTo["a"] == now && state.pendingReadTo.isEmpty)
    }

    // With no draft today, the user writes and sends their own, and it covers everything so far.
    @Test func aFailedDayStartsAtTheSend() {
        let morning = now.addingTimeInterval(86400)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "one")], unplaced: [], at: now, readTo: now)
        // A Refresh that fails a few minutes later changes nothing for the draft of today.
        state.failRun(at: now.addingTimeInterval(300), .timeout)
        expectEqual(state.readTo["a"], now)
        state.failRun(at: morning, .timeout)
        state.markSent("a", at: morning)
        expectEqual(state.start(of: "a"), morning)
    }

    // GitHub didn't answer on Wednesday, so Thursday's draft reads Wednesday again, and what's been
    // told by then is known (covered). It doesn't go back further than a week.
    @Test func whatCouldNotBeReadIsReadAgain() {
        let day: TimeInterval = 86400
        let start = now.addingTimeInterval(-day)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [result("a", "one")], unplaced: [], at: now, since: ["a": start], readTo: now,
            isPartial: true)
        state.markSent("a", at: now)
        expectEqual(state.start(of: "a"), start)
        state.redo(result("a", "two"), since: start, readTo: now, isPartial: true)
        expectEqual(state.readTo["a"], start)
        state.redo(result("a", "two"), since: start, readTo: now)
        expectEqual(state.readTo["a"], now)
        let long = now.addingTimeInterval(-30 * day)
        state.redo(result("a", "two"), since: long, readTo: now, isPartial: true)
        expectEqual(state.readTo["a"], now.addingTimeInterval(-7 * day))
        // The start isn't when the draft was read, so a send of a draft of today still counts as
        // one of it when a later run fails.
        state.failRun(at: now.addingTimeInterval(300), .timeout)
        expectEqual(state.readTo["a"], now.addingTimeInterval(-7 * day))
    }

    @Test func aCopiedDraftStaysForTheDay() throws {
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "one")], unplaced: [], at: now, readTo: now)
        state.areas["a"]?.copied = true
        let later = now.addingTimeInterval(600)
        state.apply(run: [result("a", "two")], unplaced: [], at: later, readTo: later)
        #expect(state.areas["a"]?.draft == "one" && state.readTo["a"] == now)
        let saved = try JSONDecoder().decode(DailyState.self, from: JSONEncoder().encode(state))
        expectEqual(saved.areas["a"], state.areas["a"])
        state.rollDay(to: "2026-11-19")
        state.apply(run: [result("a", "three")], unplaced: [], at: later, readTo: later)
        expectEqual(state.areas["a"]?.draft, "three")
    }

    // The first repository is picked while a draft from the board has the user's changes in it. The
    // evidence of the new draft isn't what the old one rests on, so it waits with its draft.
    @Test func theWorkOfADraftThatWaitsWaitsToo() throws {
        let later = now.addingTimeInterval(600)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "one")], unplaced: [], at: now, readTo: now)
        state.editDraft("a", text: "mine")
        var new = result("a", "two")
        new.work = AreaWork(pieces: [piece("w")], sentences: [sentence("two", ["w"])])
        state.apply(run: [new], unplaced: [], at: later, readTo: later)
        #expect(state.areas["a"]?.draft == "mine" && state.areas["a"]?.pending == "two")
        #expect(state.work["a"] == nil && state.areas["a"]?.read == now)
        let saved = try JSONDecoder().decode(DailyState.self, from: JSONEncoder().encode(state))
        expectEqual(saved.areas["a"], state.areas["a"])
        var kept = state
        kept.keepMine("a")
        #expect(kept.work["a"] == nil && kept.areas["a"]?.pendingWork == nil)
        state.usePending("a")
        #expect(state.areas["a"]?.draft == "two" && state.areas["a"]?.read == later)
        expectEqual(state.work["a"], new.work)
    }

    // A file from before drafts had their own time has only how far they had read.
    @Test func anOlderFileSaysWhenItsDraftWasRead() throws {
        let text = #"{"version":1,"areas":{"a":{"draft":"d"}},"readTo":{"a":1000}}"#
        let state = try JSONDecoder().decode(DailyState.self, from: Data(text.utf8))
        expectEqual(state.areas["a"]?.read, Date(timeIntervalSince1970: 1))
    }

    @Test func aRunLeavesASentAreaAlone() {
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(run: [result("a", "one"), result("b", "one")], unplaced: [], at: now)
        state.markSent("a", at: now)
        state.apply(run: [result("a", "nothing"), result("b", "two")], unplaced: [], at: now)
        #expect(state.areas["a"]?.draft == "one" && state.areas["b"]?.draft == "two")
        state.redo(result("a", "again"))
        expectEqual(state.areas["a"]?.draft, "again")
    }

    @Test func skipTodayAndFailures() {
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.setSkipped(true)
        #expect(state.marks.skipped)
        state.setSkipped(false)
        #expect(!state.marks.skipped)
        state.failRun(at: now, .sourceUnavailable, detail: "needs auth")
        expectEqual(
            state.lastRun,
            DailyRun(at: now, ok: false, failure: .sourceUnavailable, detail: "needs auth"))
        expectEqual(
            FailureCode.sourceUnavailable.text(detail: "needs auth", server: "board-one"),
            "Bifrost couldn't reach board-one (needs auth). "
                + "Check it in Claude Code with /mcp."
        )
        expectEqual(
            FailureCode.timeout.text(), "The run took more than 5 minutes, so Bifrost stopped it."
        )
    }

    @Test func aBadPartOfTheFileGivesItsEmptyValue() throws {
        let text = """
            {"version":1,"marks":"x","lastSent":{"a":1000,"b":"no","c":1e300},
             "areas":{"a":{"draft":"d"},"b":{"x":1}},
             "unplaced":[{"kind":"ticket","id":"1","title":"t"},{"kind":"other"}],
             "lastRun":{"at":"x"},"extra":true}
            """
        let state = try JSONDecoder().decode(DailyState.self, from: Data(text.utf8))
        expectEqual(state.marks, .fresh(""))
        expectEqual(state.lastSent, ["a": Date(timeIntervalSince1970: 1)])
        // A time that is too large reads as missing, and a save never traps.
        let huge =
            #"{"version":1,"areas":{"a":{"draft":"d","since":1e300}},"#
            + #""lastRun":{"at":1e300,"ok":true}}"#
        var big = try JSONDecoder().decode(DailyState.self, from: Data(huge.utf8))
        #expect(big.areas["a"]?.since == nil)
        #expect(big.lastRun == nil)
        big.markSent("a", at: Date(timeIntervalSince1970: 1e300))
        #expect(throws: Never.self) { try JSONEncoder().encode(big) }
        expectEqual(state.areas.keys.sorted(), ["a"])
        expectEqual(state.unplaced.count, 1)
        #expect(state.lastRun == nil)
        expectEqual(state.unknown.values["extra"], true)
        let later = try JSONDecoder().decode(DailyState.self, from: Data(#"{"version":2}"#.utf8))
        #expect(later.areas.isEmpty)
    }
}
