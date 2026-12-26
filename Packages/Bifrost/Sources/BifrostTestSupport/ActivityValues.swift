import BifrostSessions

// Made-up activity for the tests and pictures of the views: one of each state, the agents of a
// long evening and a morning after. All times count back from now, which a test gives.

extension SessionActivity {
    private static func ago(_ minutes: Int, _ now: Int) -> Int { now - minutes * 60_000 }

    package static func testWorking(now: Int) -> SessionActivity {
        SessionActivity(
            state: .working, since: ago(6, now), lastActivityAt: ago(2, now),
            tool: ToolRun("npm test -- basket", since: ago(2, now), isCommand: true),
            lastResponse: "Each voucher is rounded by itself. I'll round once, at the end.")
    }

    // One command for 34 minutes.
    package static func testLongTool(now: Int) -> SessionActivity {
        SessionActivity(
            state: .working, since: ago(52, now), lastActivityAt: ago(34, now),
            tool: ToolRun("npm run e2e", since: ago(34, now), isCommand: true))
    }

    // Nothing runs, and nothing was heard for 34 minutes.
    package static func testQuiet(now: Int) -> SessionActivity {
        SessionActivity(state: .working, since: ago(52, now), lastActivityAt: ago(34, now))
    }

    // Only the session list is known.
    package static let testListOnly = SessionActivity(state: .working)

    package static func testQuestion(now: Int) -> SessionActivity {
        SessionActivity(
            state: .question, since: ago(4, now), lastActivityAt: ago(4, now),
            request: .questions([
                SessionQuestion(
                    "Somebody can press Retry a day later, when the first key is no longer valid. "
                        + "What should happen then?",
                    choices: [
                        "Refuse it and say why", "Start again with a new key",
                        "Keep keys for a week",
                    ])
            ]))
    }

    package static func testTwoQuestions(now: Int) -> SessionActivity {
        SessionActivity(
            state: .question, since: ago(1, now), lastActivityAt: ago(1, now),
            request: .questions([
                SessionQuestion("Which currency comes first?", choices: ["Pounds", "Euros"]),
                SessionQuestion("Should old orders change?", choices: ["Yes", "No"]),
            ]))
    }

    package static func testApproval(now: Int, agent: String? = nil) -> SessionActivity {
        SessionActivity(
            state: .approval, since: ago(9, now), lastActivityAt: ago(9, now),
            request: .approval(
                .command("psql \"$LEDGER_URL\" -f migrations/0042_fix_rounding.sql"), agent: agent))
    }

    package static func testSeveralApprovals(now: Int) -> SessionActivity {
        SessionActivity(
            state: .approval, since: ago(1, now), lastActivityAt: ago(1, now), request: .several)
    }

    // The session waits, and what for isn't known.
    package static let testUnknownQuestion = SessionActivity(state: .question)
    package static let testUnknownApproval = SessionActivity(state: .approval)

    package static func testFinished(now: Int) -> SessionActivity {
        SessionActivity(
            state: .finished, since: ago(6, now), lastActivityAt: ago(6, now),
            lastResponse: "The empty search page now suggests three categories. The tests pass "
                + "here. I haven't touched the German text.")
    }

    package static func testBackground(now: Int) -> SessionActivity {
        SessionActivity(
            state: .finished, since: ago(125, now), lastActivityAt: ago(125, now),
            background: ["npm run dev"],
            lastResponse: "The fix is ready, and the dev server is running so you can try it.")
    }

    package static func testInterrupted(now: Int) -> SessionActivity {
        SessionActivity(
            state: .interrupted, since: ago(12, now), lastActivityAt: ago(12, now),
            lastResponse: "I was about to change the German text too, starting with")
    }

    package static func testError(now: Int) -> SessionActivity {
        SessionActivity(
            state: .error, since: ago(31, now), lastActivityAt: ago(31, now),
            problem: "5-hour limit reached, resets at 16:20.")
    }

    // Four agents run, one of them started by another and one with no news, and three have ended.
    package static func testAgents(now: Int) -> SessionActivity {
        SessionActivity(
            state: .waitingForAgents, since: ago(12, now), lastActivityAt: ago(1, now),
            lastResponse: "Seven agents have the stock of all the warehouses between them.",
            agents: [
                SessionAgent(
                    id: "north", task: "Stock of the north warehouse", type: "general-purpose",
                    tool: ToolRun("reading north.csv", since: ago(2, now)),
                    lastActivityAt: ago(2, now), startedAt: ago(48, now), branch: "feat/north"),
                SessionAgent(
                    id: "labels", parent: "north", task: "Labels on the shelves", type: "Explore",
                    tool: ToolRun("searching", since: ago(1, now)), lastActivityAt: ago(1, now),
                    startedAt: ago(3, now)),
                SessionAgent(
                    id: "south", task: "Stock of the south warehouse", type: "general-purpose",
                    tool: ToolRun("python3 compare.py", since: ago(21, now), isCommand: true),
                    lastActivityAt: ago(21, now), startedAt: ago(48, now)),
                SessionAgent(
                    id: "outlet", state: .inactive, task: "Stock of the outlet",
                    type: "general-purpose", lastActivityAt: ago(25, now),
                    startedAt: ago(48, now)),
                SessionAgent(
                    id: "shop", state: .finished, task: "Stock of the shop",
                    type: "general-purpose", startedAt: ago(48, now), endedAt: ago(30, now),
                    result: "All 212 items are there."),
                SessionAgent(
                    id: "prices", state: .finished, task: "Prices of last year",
                    type: "general-purpose", startedAt: ago(20, now), endedAt: ago(15, now),
                    earlier: .seconds(600), result: "Four prices were out of date."),
                SessionAgent(
                    id: "scanner", state: .failed, task: "Check of the scanner",
                    type: "general-purpose", startedAt: ago(40, now), endedAt: ago(26, now),
                    result: "No scanner is connected to this Mac."),
            ])
    }

    // One of each, for a picture or a list.
    package static func testAll(now: Int) -> [SessionActivity] {
        [
            testWorking(now: now), testLongTool(now: now), testQuiet(now: now), testListOnly,
            testQuestion(now: now), testTwoQuestions(now: now), testApproval(now: now),
            testSeveralApprovals(now: now), testUnknownQuestion, testUnknownApproval,
            testFinished(now: now), testBackground(now: now), testInterrupted(now: now),
            testError(now: now), testAgents(now: now), SessionActivity(state: .parked),
            SessionActivity(),
        ]
    }
}

extension RecentActivity {
    // Four hours away, with half an hour of sleep and three sessions.
    package static func test(now: Int) -> RecentActivity {
        let ago = { (minutes: Int) in now - minutes * 60_000 }
        return RecentActivity(
            away: Span(from: ago(240), to: now), asleep: [Span(from: ago(77), to: ago(47))],
            sessions: [
                Session(
                    id: "stock-count", name: "stock-count",
                    events: [
                        Event(id: 1, at: ago(234), kind: .finished, agent: "Stock of the shop"),
                        Event(id: 2, at: ago(148), kind: .finished, agent: "Prices of last year"),
                        Event(id: 3, at: ago(111), kind: .failed, agent: "Check of the scanner"),
                        Event(
                            id: 6, at: ago(5), kind: .question,
                            text: "Which warehouse should be counted first?"),
                    ]),
                Session(
                    id: "vat-report", name: "vat-report",
                    events: [
                        Event(id: 5, at: ago(83), kind: .error, text: "Connection lost.")
                    ]),
                Session(
                    id: "search-copy", name: "search-copy",
                    events: [
                        Event(
                            id: 4, at: ago(171), kind: .finished,
                            text: "The empty search page now suggests three categories.")
                    ]),
            ])
    }
}
