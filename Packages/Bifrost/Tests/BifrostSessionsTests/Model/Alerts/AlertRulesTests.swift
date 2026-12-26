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
        expectEqual(AlertRules.maxNotifications, 3)
        expectEqual(AlertRules.soundGap, .seconds(2))
    }

    // The first update after the start has no tracks before it, so it only records them. A red
    // box of that update has its sound spent, and a prompt or an error its alert too.
    @Test func theFirstUpdateOnlyRecordsTheTracks() {
        let found = AlertRules.newBoxes(
            nil, [alertRow(a, .red(.prompt, since: 5)), alertRow("x2", .none)])
        #expect(found.added.isEmpty)
        #expect(!found.soundDue)
        expectEqual(found.tracks[a], AlertTrack(needsYou: true, soundSpent: true, causeSpent: true))
        expectEqual(found.tracks["x2"], AlertTrack())
    }

    @Test func aSessionThatGoesAwayLosesItsTrack() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .yellow(since: 1))])
        let next = AlertRules.newBoxes(first.tracks, [])
        #expect(next.tracks.isEmpty)
        #expect(next.added.isEmpty)
    }

    // Fifteen agents wake their session one by one. The first end tells, as the answer may ask
    // something, the ones between stay quiet, and the one after the last agent tells again.
    @Test func aTurnThatEndsWhileAgentsWorkLeavesThePromptForTheRealEnd() {
        var tracks: [String: AlertTrack] = AlertRules.newBoxes(nil, [alertRow(a, .none)]).tracks
        func ends(_ state: SessionActivity.State, at: Int, prompt: Int) -> Int {
            tracks = AlertRules.newBoxes(tracks, [alertRow(a, .none, state: .working)]).tracks
            var row = alertRow(a, .yellow(since: at))
            row.personPrompt = prompt
            row.activity.state = state
            let found = AlertRules.newBoxes(tracks, [row])
            tracks = found.tracks
            return found.added.count
        }
        expectEqual(ends(.waitingForAgents, at: 10, prompt: 5), 1)
        for turn in 1...14 { expectEqual(ends(.waitingForAgents, at: 10 + turn, prompt: 5), 0) }
        expectEqual(ends(.finished, at: 30, prompt: 5), 1)
        expectEqual(ends(.finished, at: 31, prompt: 5), 0)
        expectEqual(ends(.waitingForAgents, at: 32, prompt: 5), 0)
        // A prompt while the agents work counts by itself.
        expectEqual(ends(.waitingForAgents, at: 41, prompt: 40), 1)
        expectEqual(ends(.finished, at: 42, prompt: 40), 1)
    }

    // A change of the time, of the colour or of the cause is not a new box in one requirement.
    @Test func aChangeOfTheBoxIsNotANewBoxUntilTheSessionWorks() {
        let previous = AlertRules.newBoxes(nil, [alertRow(a, .yellow(since: 1000))]).tracks
        func added(_ rows: [SessionRow]) -> Int { AlertRules.newBoxes(previous, rows).added.count }
        expectEqual(added([alertRow(a, .yellow(since: 2000))]), 0)
        expectEqual(added([alertRow(a, .red(.escalated, since: 1000))]), 0)
        expectEqual(added([alertRow(a, .none)]), 0)
        expectEqual(added([alertRow(a, .yellow(since: 2000), state: .working)]), 1)
        expectEqual(added([alertRow(a, .yellow(since: 2000), busyAt: 50)]), 1)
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
            expectEqual(added(row(live: live, state: .working)), 1)
            expectEqual(added(row(live: live, busy: true)), (live ? 0 : 1))
            expectEqual(added(row(live: live, busyAt: 50)), (live ? 0 : 1))
            expectEqual(added(row(live: live)), 0)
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
        expectEqual(prompted.added.map(\.alert), [.red(.escalated, since: 20)])
        #expect(prompted.soundDue)
    }

    // A requirement's box plays its sound when it turns red, and its first prompt or error alerts
    // with a sound of its own, also after a yellow box that notified and escalated. A second
    // prompt or error in the same requirement gives nothing.
    @Test func aPromptOrAnErrorAlertsOnceInARequirementAfterAYellowBox() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .none)])
        let yellow = AlertRules.newBoxes(first.tracks, [alertRow(a, .yellow(since: 1))])
        expectEqual(yellow.added.count, 1)
        #expect(!yellow.soundDue)
        let red = AlertRules.newBoxes(yellow.tracks, [alertRow(a, .red(.escalated, since: 9))])
        #expect(red.added.isEmpty)
        #expect(red.soundDue)
        let prompt = AlertRules.newBoxes(red.tracks, [alertRow(a, .red(.prompt, since: 10))])
        expectEqual(prompt.added.map(\.alert), [.red(.prompt, since: 10)])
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
        expectEqual(error.added.map(\.alert), [.red(.error, since: 10)])
        #expect(error.soundDue)
    }

    // A prompt box that clears and comes back with no work between is the same requirement, and
    // the prompt has had its alert, so it gives nothing more.
    @Test func aPromptBoxThatClearsAndComesBackGivesOneAlert() {
        let first = AlertRules.newBoxes(nil, [alertRow(a, .none)])
        let prompt = AlertRules.newBoxes(first.tracks, [alertRow(a, .red(.prompt, since: 1))])
        expectEqual(prompt.added.count, 1)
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
        expectEqual(found.added.map(\.sessionId), ids.reversed())
        expectEqual(
            found.added.first,
            NewBox(
                sessionId: ids[2], name: "n2", alert: .red(.prompt, since: 7),
                state: .needsYou))
    }

    @Test func theTextsOfAYellowBoxARedBoxAndAnError() {
        let yellow = AlertRules.text(box(.yellow(since: 1), .idle))
        expectEqual(yellow.title, "bifrost-test-a")
        expectEqual(yellow.body, "Finished")
        let red = AlertRules.text(box(.red(.prompt, since: 1), .needsYou))
        expectEqual(red.body, "Requires attention")
        expectEqual(
            AlertRules.text(box(.red(.error, since: 1), .error)).body,
            "Error")
    }

    // The words are those of the row, and never what the session asks.
    @Test func theTextOfAPromptSaysWhatItIs() {
        func body(_ state: SessionActivity.State) -> String? {
            var row = alertRow(a, .none)
            let previous = AlertRules.newBoxes(nil, [row]).tracks
            row.alert = .red(state == .finished ? .escalated : .prompt, since: 1)
            row.activity = SessionActivity(
                state: state, request: .questions([SessionQuestion("Ship it now?")]))
            return AlertRules.newBoxes(previous, [row]).added.first.map(AlertRules.text)?.body
        }
        expectEqual(body(.question), "Question")
        expectEqual(body(.approval), "Requires approval")
        expectEqual(body(.finished), "Requires attention")
    }

    @Test func theSummaryNamesTheNumberOfSessions() {
        let summary = AlertRules.summary(count: 8)
        expectEqual(summary.title, "Bifrost")
        expectEqual(summary.body, "8 sessions require attention")
    }
}
