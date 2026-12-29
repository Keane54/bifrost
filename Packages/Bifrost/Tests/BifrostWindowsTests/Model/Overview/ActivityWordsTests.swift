import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

// The words for each state of a session and an agent (docs/behaviour/overview.md, "A row").
// A wrong word here is a wrong word everywhere.
private let now = 1_800_000_000_000

private func words(
    _ activity: SessionActivity, state: SessionState = .working, alert: SessionAlert = .none
) -> ActivityWords {
    var row = SessionRow.test(sessionId: "s", state: state)
    row.alert = alert
    row.activity = activity
    return .of(row, now: now)
}

private func ago(_ minutes: Int) -> Int { now - minutes * 60_000 }

@Suite("activity words")
struct ActivityWordsTests {
    @Test(arguments: [
        (SessionActivity.testWorking(now: now), "Working, npm test -- basket, 2 min"),
        (.testLongTool(now: now), "Working, npm run e2e, 34 min"),
        (.testQuiet(now: now), "Working, last activity 34 min ago"),
        (.testListOnly, "Working..."),
        (.testQuestion(now: now), "Question"),
        (.testTwoQuestions(now: now), "2 questions"),
        (.testUnknownQuestion, "Question"),
        (.testApproval(now: now), "Requires approval"),
        (.testSeveralApprovals(now: now), "Requires approval"),
        (.testUnknownApproval, "Requires approval"),
        (.testFinished(now: now), "Idle"),
        (.testBackground(now: now), "Idle, active background processes"),
        (.testInterrupted(now: now), "Interrupted"),
        (.testError(now: now), "Error"),
        (.testAgents(now: now), "Waiting for 3 agents"),
        (SessionActivity(state: .parked), "Parked"),
    ])
    func eachStateHasItsWords(_ activity: SessionActivity, _ text: String) {
        expectEqual(words(activity).text, text)
    }

    // It's a new response until somebody opens it, and as long as it waits.
    @Test(arguments: [SessionAlert.yellow(since: 0), .red(.escalated, since: 0)])
    func aTurnThatEndedIsANewResponseUntilItsRead(_ alert: SessionAlert) {
        let new = words(.testBackground(now: now), state: .needsYou, alert: alert)
        expectEqual(new.text, "New response, active background processes")
        expectEqual(new.tone, .new)
        // Its agents still work, so it goes on by itself.
        let agents = words(.testAgents(now: now), state: .needsYou, alert: alert)
        expectEqual(agents.text, "Waiting for 3 agents")
        expectEqual(agents.tone, .active)
    }

    // With no live plugin there's only the state of the session list.
    @Test func withoutTheLivePluginTheListGivesTheWords() {
        expectEqual(words(SessionActivity()).text, "Working...")
        let idle = words(SessionActivity(), state: .idle)
        expectEqual(idle.text, "Idle")
        expectEqual(idle.tone, .dim)
        let new = words(SessionActivity(), state: .needsYou, alert: .yellow(since: 0))
        expectEqual(new.text, "New response")
        expectEqual(new.tone, .new)
        expectEqual(new.sign, .finished)
        let asks = words(SessionActivity(), state: .needsYou, alert: .red(.prompt, since: 0))
        expectEqual(asks.text, "Needs attention")
        expectEqual(asks.tone, .red)
        expectEqual(asks.sign, .asks)
    }

    @Test func anErrorIsRedAndOneThatWasReadHasNoColour() {
        expectEqual(words(.testFinished(now: now), state: .idle).tone, .active)
        expectEqual(words(.testError(now: now), state: .error).tone, .red)
        // One that ended by itself is parked in the list, and its error still stands out.
        expectEqual(words(.testError(now: now), state: .parked).tone, .red)
    }

    // A time is amber from half an hour, and nothing is said about a pause of under ten minutes.
    @Test func theTimeTurnsAmberFromHalfAnHour() {
        func tool(_ minutes: Int) -> ActivityWords.Piece? {
            words(
                SessionActivity(
                    state: .working, lastActivityAt: ago(minutes),
                    tool: ToolRun("npm test", since: ago(minutes)))
            ).rest.last
        }
        expectEqual(tool(29), ActivityWords.Piece("29 min", .quiet))
        expectEqual(tool(30), ActivityWords.Piece("30 min", .amber))
        func quiet(_ minutes: Int) -> String {
            words(SessionActivity(state: .working, lastActivityAt: ago(minutes))).text
        }
        expectEqual(quiet(9), "Working")
        expectEqual(quiet(10), "Working, last activity 10 min ago")
    }

    @Test func eachAgentHasItsWords() {
        let agents = SessionActivity.testAgents(now: now).agents
        expectEqual(
            agents.map { ActivityWords.of($0, now: now).text },
            [
                "Working, reading north.csv, 2 min", "Working, searching, 1 min",
                "Working, python3 compare.py, 21 min", "Last activity 25 min ago",
                "Finished 30 min ago", "Finished 15 min ago", "Failed 26 min ago",
            ])
        let stopped = SessionAgent(id: "a", state: .stopped, endedAt: now)
        expectEqual(ActivityWords.of(stopped, now: now).text, "Interrupted just now")
    }

    @Test func aLengthIsInWholeMinutes() {
        let lengths = [0, 1, 59, 60, 251, 1439, 1440, 4400].map {
            ActivityWords.length(ago($0), now)
        }
        expectEqual(
            lengths, ["now", "1 min", "59 min", "1 h", "4 h 11 min", "23 h 59 min", "1 d", "3 d"])
        // A clock that went back gives no negative time.
        expectEqual(ActivityWords.length(now + 5_000, now), "now")
    }
}
