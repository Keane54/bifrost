import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostSessions
@testable import BifrostWindows

private let now = 1_800_000_000_000

private func row(
    _ id: String, _ activity: SessionActivity = SessionActivity(), alert: SessionAlert = .none,
    kind: SessionKind = .owned
) -> SessionRow {
    var row = SessionRow.test(sessionId: id, name: id, kind: kind, cwd: "/work/demo/app")
    row.activity = activity
    row.alert = alert
    return row
}

// What stands above the rows of an Overview (docs/behaviour/overview.md, "Above the table").
@Suite("Overview top")
struct OverviewTopTests {
    // A new question goes under the ones that wait already, so nothing moves under the pointer.
    @Test func theOldestQuestionComesFirst() {
        let rows = [
            row("new", .testTwoQuestions(now: now)), row("idle", .testFinished(now: now)),
            row("old", .testApproval(now: now)), row("middle", .testQuestion(now: now)),
        ]
        let top = OverviewTop(rows: rows, pulls: PullsWaiting(toReview: 2, failedChecks: 1))
        expectEqual(top.asks.map(\.id), ["old", "middle", "new"])
        expectEqual(top.count, 4)
        expectEqual(top.pulls, "2 to review, 1 with failed checks")
        expectEqual(top.spots, [.ask("old"), .ask("middle"), .ask("new"), .pulls])
    }

    @Test func aFinishedSessionOrAnErrorIsNoQuestion() {
        let rows = [
            row("a", .testFinished(now: now), alert: .yellow(since: 1)),
            row("b", .testError(now: now), alert: .red(.error, since: 1)),
            row("c", .testWorking(now: now)),
        ]
        #expect(OverviewTop(rows: rows).asks.isEmpty)
    }

    // The command shows only while exactly one is undecided.
    @Test func whatIsNotKnownIsNotShown() {
        func body(_ activity: SessionActivity) -> OverviewTop.Ask.Body? {
            OverviewTop(rows: [row("a", activity)]).asks.first?.body
        }
        expectEqual(
            body(.testApproval(now: now)),
            .call(
                label: "Command", text: "psql \"$LEDGER_URL\" -f migrations/0042_fix_rounding.sql"))
        expectEqual(body(.testSeveralApprovals(now: now)), nil)
        expectEqual(body(.testUnknownApproval), nil)
        expectEqual(body(.testUnknownQuestion), nil)
    }

    // Somebody answers it in the session, so it needs the user whether or not it's known what for.
    @Test func aPromptNobodyCanExplainStillShows() throws {
        let asks = OverviewTop(rows: [row("a", alert: .red(.prompt, since: 5))]).asks
        let ask = try #require(asks.first)
        expectEqual(ask.body, nil)
        expectEqual(ask.button, "Open")
        expectEqual(ask.since, 5)
    }

    // It's in Requires attention, and once it's answered it doesn't come back as a line down here.
    // What the session did before it stays.
    @Test func aQuestionNothingCameAfterIsNotRecent() throws {
        func event(_ id: Int, _ kind: RecentActivity.Kind) -> RecentActivity.Event {
            RecentActivity.Event(id: id, at: now, kind: kind)
        }
        var recent = RecentActivity(
            away: RecentActivity.Span(from: now - 7_200_000, to: now), asleep: [],
            sessions: [
                RecentActivity.Session(id: "asks", name: "asks", events: [event(1, .question)]),
                RecentActivity.Session(
                    id: "worked", name: "worked",
                    events: [event(2, .question), event(3, .finished), event(4, .approval)]),
                RecentActivity.Session(
                    id: "went on", name: "went on",
                    events: [event(5, .question), event(6, .finished)]),
            ])
        let shown = try #require(OverviewTop(rows: [], recent: recent).recent)
        expectEqual(shown.sessions.map(\.id), ["worked", "went on"])
        expectEqual(shown.sessions.map { $0.events.map(\.id) }, [[2, 3], [5, 6]])
        recent.sessions.removeLast(2)
        expectEqual(OverviewTop(rows: [], recent: recent).recent, nil)
    }

    @Test func theNextAlertGoesFromQuestionsToErrorsToTheRest() {
        let rows = [
            row("yellow", .testFinished(now: now), alert: .yellow(since: 1)),
            row("error", .testError(now: now), alert: .red(.error, since: 5)),
            row("ask", .testQuestion(now: now), alert: .red(.prompt, since: 9)),
            row("none", .testWorking(now: now)),
        ]
        let top = OverviewTop(rows: rows, pulls: PullsWaiting(toReview: 1, failedChecks: 0))
        expectEqual(
            top.alerts(rows: rows).map(\.spot),
            [.ask("ask"), .pulls, .row("error"), .row("yellow")])
    }

    // The start isn't a session yet, but it can't go on without the user either.
    @Test func aStartThatWaitsForTrustIsFirst() throws {
        let rows = [row("ask", .testQuestion(now: now))]
        let starts = [
            StartingSession(id: 1, name: "runs", cwd: "/work/demo/app"),
            StartingSession(
                id: 2, name: "new", cwd: "/work/demo/web",
                refused: RefusedFolder(path: "/work/demo/web")),
        ]
        let top = OverviewTop(rows: rows, starting: starts)
        expectEqual(top.asks.map(\.name), ["new", "ask"])
        expectEqual(top.asks.first?.body, .call(label: "Requires trust", text: "/work/demo/web"))
        expectEqual(top.spots, [.trust, .ask("ask")])
        expectEqual(top.alerts(rows: rows).map(\.spot), [.trust, .ask("ask")])
        expectEqual(top.count, 2)
    }

    @Test func aTerminalNobodyKnowsHasNoButton() {
        let asks = OverviewTop(
            rows: [
                row("own", .testQuestion(now: now)),
                row("far", .testQuestion(now: now), kind: .external),
            ]
        ).asks
        expectEqual(asks.map(\.canOpen), [true, false])
    }

    // A key somebody turned off has no hint, unless no other button does the same. Without the
    // keyboard only the way back shows.
    @Test func theHintsFollowTheKeys() {
        func texts(
            _ subject: KeyHints.Subject, _ keys: KeyMap = .defaults, hasKeyboard: Bool = true
        ) -> [String] {
            KeyHints.hints(subject, keys: keys, hasKeyboard: hasKeyboard).map(\.text)
        }
        expectEqual(
            texts(.ask(button: "Open and answer")), ["Move", "Open and answer", "Next alert"])
        expectEqual(texts(.recent), ["Move", "Dismiss all", "Next alert"])
        let off = KeyMap([.dismiss: .off, .toggleDetails: .off])
        expectEqual(texts(.recent, off), ["Move", "Dismiss all", "Next alert"])
        expectEqual(KeyHints.hints(.recent, keys: off, hasKeyboard: true)[1].key, nil)
        let session = KeyHints.Subject.session(hasAgents: true, canMessage: false)
        expectEqual(texts(session), ["Move", "Open", "Agents", "Details", "Next alert"])
        expectEqual(texts(session, off), ["Move", "Open", "Agents", "Next alert"])
        expectEqual(texts(.recent, hasKeyboard: false), ["Back to Overview"])
        // A parked session has nothing to open.
        let parked = KeyHints.Subject.session(hasAgents: false, canMessage: false, canOpen: false)
        expectEqual(texts(parked), ["Move", "Details", "Next alert"])
    }

    // After a weekend "at 14:03" could be any day.
    @Test func whatHappenedOnAnotherDayHasTheDay() throws {
        let old = now - 3 * 24 * 3_600_000
        var recent = RecentActivity.test(now: now)
        recent.sessions = [
            RecentActivity.Session(
                id: "old", name: "old",
                events: [RecentActivity.Event(id: 1, at: old, kind: .finished, text: "Done.")])
        ]
        recent.asleep = [RecentActivity.Span(from: old, to: now)]
        let items = OverviewTopItem.items(
            OverviewTop(rows: [], recent: recent), spot: nil, open: ["old"], now: now)
        let line = items.compactMap { item -> OverviewTopItem.Recent? in
            if case .recent(let line) = item { line } else { nil }
        }.first
        expectEqual(line?.parts.last?.text, "Finished at \(TimeText.dayClock(old))")
        expectEqual(line?.lines?.first?.time, TimeText.dayClock(old))
        #expect(
            items.contains(
                .note("Mac asleep from \(TimeText.dayClock(old)) to \(TimeText.clock(now))")))
    }
}
