import BifrostSessions
import BifrostTestSupport
import Testing

// The rules of the box alerts (the sections "New boxes" and "The texts" of
// docs/behaviour/alerts.md): which boxes of the rows are new, and the text of each notification.

private let a = "aaaaaaaa-0000-4000-8000-000000000001"

private func box(_ alert: SessionAlert, _ state: SessionState) -> NewBox {
    NewBox(sessionId: a, name: "bifrost-test-a", alert: alert, state: state)
}

@Suite("alert rules")
struct AlertRulesTests {
    @Test func theLimitsAre3NotificationsAnd2Seconds() {
        #expect(AlertRules.maxNotifications == 3)
        #expect(AlertRules.soundGap == .seconds(2))
    }

    // The first update after the start has no tracks before it, so it only records them. A red
    // box of that update has its sound spent, and a prompt or an error its alert too.
    @Test func theFirstUpdateOnlyRecordsTheTracks() {
        let found = AlertRules.newBoxes(
            nil, [alertRow(a, .red(.prompt, since: 5)), alertRow("x2", .none)])
        #expect(found.added.isEmpty)
        #expect(!found.soundDue)
        #expect(found.tracks[a] == AlertTrack(needsYou: true, soundSpent: true, causeSpent: true))
        #expect(found.tracks["x2"] == AlertTrack())
    }

    @Test func aSessionThatGoesAwayLosesItsTrack() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .yellow(since: 1))])
        let next = AlertRules.newBoxes(first.tracks, [])
        #expect(next.tracks.isEmpty)
        #expect(next.added.isEmpty)
    }

    // A change of the time, of the colour or of the cause is not a new box in one requirement.
    @Test func aChangeOfTheBoxIsNotANewBoxUntilTheSessionWorks() {
        let previous = AlertRules.newBoxes(nil, [alertRow(a, .yellow(since: 1000))]).tracks
        func added(_ rows: [SessionRow]) -> Int { AlertRules.newBoxes(previous, rows).added.count }
        #expect(added([alertRow(a, .yellow(since: 2000))]) == 0)
        #expect(added([alertRow(a, .red(.escalated, since: 1000))]) == 0)
        #expect(added([alertRow(a, .none)]) == 0)
        #expect(added([alertRow(a, .yellow(since: 2000), state: .working)]) == 1)
        #expect(added([alertRow(a, .yellow(since: 2000), busyAt: 50)]) == 1)
    }

    // The session list keeps a live session busy while its background agents or tasks run, long
    // after its turn ended, so only the working state is work for a live row. A row that isn't
    // live still counts the start of a busy run, but not a row that was already busy.
    @Test func aLiveRowWorksOnlyInTheWorkingState() {
        func row(
            live: Bool, busy: Bool = false, busyAt: Int = 10, state: SessionState? = nil
        ) -> SessionRow {
            var row = alertRow(a, .yellow(since: 2000), state: state, busyAt: busyAt)
            row.live = live
            row.status = busy ? .busy : .idle
            return row
        }
        for live in [false, true] {
            let previous = AlertRules.newBoxes(nil, [row(live: live)]).tracks
            func added(_ next: SessionRow) -> Int {
                AlertRules.newBoxes(previous, [next]).added.count
            }
            #expect(added(row(live: live, state: .working)) == 1)
            #expect(added(row(live: live, busy: true)) == (live ? 0 : 1))
            #expect(added(row(live: live, busyAt: 50)) == (live ? 0 : 1))
            #expect(added(row(live: live)) == 0)
        }
        let busy = AlertRules.newBoxes(nil, [row(live: false, busy: true)]).tracks
        let again = AlertRules.newBoxes(busy, [row(live: false, busy: true, busyAt: 50)])
        #expect(again.added.isEmpty)
    }

    // An escalated box has no cause of its own, so when it starts a requirement it follows the
    // yellow rule: it alerts only after a new prompt of a person, and a quiet one plays no sound.
    @Test func anEscalatedBoxThatStartsARequirementFollowsTheYellowRule() {
        func row(_ alert: SessionAlert, prompt: Int, state: SessionState? = nil) -> SessionRow {
            var row = alertRow(a, alert, state: state)
            row.live = true
            row.personPrompt = prompt
            return row
        }
        let first = AlertRules.newBoxes(nil, [row(.none, prompt: 0)])
        let quiet = AlertRules.newBoxes(first.tracks, [row(.red(.escalated, since: 9), prompt: 0)])
        #expect(quiet.added.isEmpty)
        #expect(!quiet.soundDue)
        let worked = AlertRules.newBoxes(quiet.tracks, [row(.none, prompt: 1, state: .working)])
        let prompted = AlertRules.newBoxes(
            worked.tracks, [row(.red(.escalated, since: 20), prompt: 1)])
        #expect(prompted.added.map(\.alert) == [.red(.escalated, since: 20)])
        #expect(prompted.soundDue)
    }

    // A requirement's box plays its sound when it turns red, and its first prompt or error alerts
    // with a sound of its own, also after a yellow box that notified and escalated. A second
    // prompt or error in the same requirement gives nothing.
    @Test func aPromptOrAnErrorAlertsOnceInARequirementAfterAYellowBox() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .none)])
        let yellow = AlertRules.newBoxes(first.tracks, [alertRow(a, .yellow(since: 1))])
        #expect(yellow.added.count == 1)
        #expect(!yellow.soundDue)
        let red = AlertRules.newBoxes(yellow.tracks, [alertRow(a, .red(.escalated, since: 9))])
        #expect(red.added.isEmpty)
        #expect(red.soundDue)
        let prompt = AlertRules.newBoxes(red.tracks, [alertRow(a, .red(.prompt, since: 10))])
        #expect(prompt.added.map(\.alert) == [.red(.prompt, since: 10)])
        #expect(prompt.soundDue)
        let error = AlertRules.newBoxes(
            prompt.tracks, [alertRow(a, .red(.error, since: 11), state: .error)])
        #expect(error.added.isEmpty)
        #expect(!error.soundDue)
    }

    // A quiet yellow box (no prompt of a person before it) gives no alert, and neither does its
    // escalation. A red box with its own cause in the same requirement gives the alert.
    @Test func aRedBoxWithItsOwnCauseAfterAQuietYellowBoxAlerts() {
        func row(_ alert: SessionAlert) -> SessionRow {
            var row = alertRow(a, alert)
            row.personPrompt = 0
            return row
        }
        let first = AlertRules.newBoxes(nil, [row(.none)])
        let quiet = AlertRules.newBoxes(first.tracks, [row(.yellow(since: 1))])
        #expect(quiet.added.isEmpty)
        let escalated = AlertRules.newBoxes(quiet.tracks, [row(.red(.escalated, since: 9))])
        #expect(escalated.added.isEmpty)
        #expect(!escalated.soundDue)
        let error = AlertRules.newBoxes(escalated.tracks, [row(.red(.error, since: 10))])
        #expect(error.added.map(\.alert) == [.red(.error, since: 10)])
        #expect(error.soundDue)
    }

    // A prompt box that clears and comes back with no work between is the same requirement, and
    // the prompt has had its alert, so it gives nothing more.
    @Test func aPromptBoxThatClearsAndComesBackGivesOneAlert() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .none)])
        let prompt = AlertRules.newBoxes(first.tracks, [alertRow(a, .red(.prompt, since: 1))])
        #expect(prompt.added.count == 1)
        #expect(prompt.soundDue)
        let cleared = AlertRules.newBoxes(prompt.tracks, [alertRow(a, .none)])
        let back = AlertRules.newBoxes(cleared.tracks, [alertRow(a, .red(.prompt, since: 5))])
        #expect(back.added.isEmpty)
        #expect(!back.soundDue)
    }

    // A new box keeps the name and the state of its row.
    @Test func theNewBoxesComeInTheOrderOfTheRows() {
        let ids = alertIds(3)
        let previous = AlertRules.newBoxes(nil, ids.map { alertRow($0, .none) }).tracks
        let rows = ids.reversed().map {
            alertRow($0, .red(.prompt, since: 7), name: "n\($0.suffix(1))")
        }
        let found = AlertRules.newBoxes(previous, rows)
        #expect(found.added.map(\.sessionId) == ids.reversed())
        #expect(
            found.added.first
                == NewBox(
                    sessionId: ids[2], name: "n2", alert: .red(.prompt, since: 7),
                    state: .needsYou))
    }

    @Test func theTextsOfAYellowBoxARedBoxAndAnError() {
        let yellow = AlertRules.text(box(.yellow(since: 1), .idle))
        #expect(yellow.title == "bifrost-test-a")
        #expect(yellow.body == "Claude finished its turn.")
        let red = AlertRules.text(box(.red(.prompt, since: 1), .needsYou))
        #expect(red.body == "Claude needs you.")
        #expect(
            AlertRules.text(box(.red(.error, since: 1), .error)).body
                == "The session stopped with an error.")
    }

    @Test func theSummaryNamesTheNumberOfSessions() {
        let summary = AlertRules.summary(count: 8)
        #expect(summary.title == "Bifrost")
        #expect(summary.body == "8 sessions need you.")
    }
}
