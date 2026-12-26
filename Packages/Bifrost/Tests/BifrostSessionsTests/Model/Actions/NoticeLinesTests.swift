// The notices of the actions while a Delete runs (docs/behaviour/actions.md, "Notices during a
// Delete"): the Delete notice stays until the last Delete ends, and a new notice waits for that
// end.
import BifrostTestSupport
import Testing

@testable import BifrostSessions

private let deleting = "Deleting the session..."
private let checking = "Checking for unmerged work..."
private let writing = "Writing the hand-over note..."

// The notices and a notice line that applies their effects, as TimedLine does: a new text replaces
// the last one, a hide removes the text of its ID, and the last text that stays is back after one
// that went.
private struct Line {
    var notices = DeleteNotices(deletingText: deleting)
    var text: String?
    var untilHidden = false
    private var shownId = 0
    private var lasting: [(id: Int, text: String)] = []

    // Make the change, then apply its effects to the line.
    mutating func run(_ change: (inout DeleteNotices) -> Void) {
        change(&notices)
        for effect in notices.takeEffects() {
            switch effect {
            case .show(let id, let next, let until):
                shownId = id
                text = next
                untilHidden = until
                lasting.removeAll { $0.id == id }
                if until { lasting.append((id, next)) }
            case .hide(let id):
                hide(id)
            }
        }
    }

    // The time of a notice that isn't until its hide ran out.
    mutating func timeRunsOut() { hide(shownId) }

    private mutating func hide(_ id: Int) {
        lasting.removeAll { $0.id == id }
        guard id == shownId else { return }
        shownId = lasting.last?.id ?? 0
        text = lasting.last?.text
        untilHidden = text != nil
    }
}

@Suite("the notices while a Delete runs")
struct NoticeLinesTests {
    @Test func aNoticeShowsAtOnceWhenNoDeleteRuns() {
        var line = Line()
        line.run { $0.notify("Resumed 1 session.") }
        expectEqual(line.text, "Resumed 1 session.")
        #expect(!line.untilHidden)
    }

    @Test func theDeleteNoticeStaysUntilTheDeleteEnds() {
        var line = Line()
        line.run { $0.startDelete() }
        expectEqual(line.text, deleting)
        #expect(line.untilHidden)
        line.run { $0.endDelete() }
        #expect(line.text == nil)
    }

    @Test func theLastNewNoticeShowsOnlyAfterTheDeleteEnds() {
        var line = Line()
        line.run { $0.startDelete() }
        line.run { $0.notify("Another dialog is open. Finish that one first.") }
        expectEqual(line.text, deleting)
        line.run { $0.notify("Resumed 2 sessions.") }
        expectEqual(line.text, deleting)
        line.run { $0.endDelete() }
        // The last notice shows, for the normal time.
        expectEqual(line.text, "Resumed 2 sessions.")
        #expect(!line.untilHidden)
    }

    @Test func theDeleteNoticeStaysUntilTheLastOfTwoDeletesEnds() {
        var line = Line()
        line.run { $0.startDelete() }
        line.run { $0.startDelete() }
        line.run { $0.notify("Resumed 1 session.") }
        line.run { $0.endDelete() }
        expectEqual(line.text, deleting)
        line.run { $0.endDelete() }
        expectEqual(line.text, "Resumed 1 session.")
    }

    @Test func aNoticeUntilHiddenShowsUntilItsHideWhenNoDeleteRuns() {
        var line = Line()
        var shown = 0
        line.run { shown = $0.showUntilHidden(checking) }
        expectEqual(line.text, checking)
        #expect(line.untilHidden)
        line.run { $0.hide(shown) }
        #expect(line.text == nil)
    }

    // A Hand over runs for minutes, and any notice in that time took its own for good.
    @Test func aNoticeUntilHiddenIsBackAfterATimedOne() {
        var line = Line()
        var shown = 0
        line.run { shown = $0.showUntilHidden(writing) }
        line.run { $0.notify("Resumed 1 session.") }
        expectEqual(line.text, "Resumed 1 session.")
        line.timeRunsOut()
        expectEqual(line.text, writing)
        line.run { $0.notify("Resumed 2 sessions.") }
        line.run { $0.hide(shown) }
        expectEqual(line.text, "Resumed 2 sessions.")
        line.timeRunsOut()
        #expect(line.text == nil)
    }

    // The notice of the Delete stays on top, and what still goes on after it shows then.
    @Test func aNoticeUntilHiddenDuringADeleteShowsAfterIt() {
        var line = Line()
        var (check, write) = (0, 0)
        line.run { $0.startDelete() }
        line.run { check = $0.showUntilHidden(checking) }
        line.run { write = $0.showUntilHidden(writing) }
        expectEqual(line.text, deleting)
        line.run { $0.hide(check) }
        expectEqual(line.text, deleting)
        line.run { $0.endDelete() }
        expectEqual(line.text, writing)
        line.run { $0.hide(write) }
        #expect(line.text == nil)
    }

    @Test func aDeleteThatStartsDuringACheckReplacesTheCheckNotice() {
        var line = Line()
        var shown = 0
        line.run { shown = $0.showUntilHidden(checking) }
        line.run { $0.startDelete() }
        line.run { $0.hide(shown) }
        expectEqual(line.text, deleting)
    }

    @Test func anExtraEndDoesNothing() {
        var line = Line()
        line.run { $0.endDelete() }
        line.run { $0.notify("Resumed 1 session.") }
        expectEqual(line.text, "Resumed 1 session.")
        // The count stays at 0, so the next Delete still keeps its notice until it ends.
        line.run { $0.startDelete() }
        line.run { $0.notify("Resumed 2 sessions.") }
        expectEqual(line.text, deleting)
        line.run { $0.endDelete() }
        expectEqual(line.text, "Resumed 2 sessions.")
    }

    @Test func eachShowHasANewIdAndTheEffectsGoAfterATake() {
        var notices = DeleteNotices(deletingText: deleting)
        notices.notify("a")
        notices.notify("b")
        expectEqual(
            notices.takeEffects(),
            [
                .show(1, "a", untilHidden: false), .show(2, "b", untilHidden: false),
            ])
        #expect(notices.takeEffects().isEmpty)
    }
}
