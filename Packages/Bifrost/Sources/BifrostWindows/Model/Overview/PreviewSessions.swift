// The sessions of the small Bifrost in Settings (docs/behaviour/settings.md, "The small Bifrost"),
// and what happens to them. They're made up, so the preview never shows or touches a real one.
import BifrostSessions

package struct PreviewSessions: Sendable, Equatable {
    package private(set) var rows: [SessionRow]
    package let pulls = PullsWaiting(
        toReview: ["uploads#482", "search#219", "docs#58"], failedChecks: ["web#77"])
    // What happens next.
    private var turn = 0

    // The one that's open in it.
    package static let open = "Basket totals"

    package init(now: Int) {
        func row(
            _ number: Int, _ name: String, _ project: String, _ minutes: Int, context: Double,
            _ activity: SessionActivity
        ) -> SessionRow {
            var row = SessionRow(
                sessionId: "5a0e000\(number)-0000-4000-8000-000000000000", name: name,
                claudeName: name, kind: .owned, cwd: "/work/\(project)", status: .unknown,
                state: .idle, lastActivity: 0, startedAt: 0)
            row.usage = LiveUsage(contextPercent: context)
            row.show(activity, since: now - minutes * 60_000)
            return row
        }
        func asks(_ text: String, _ choices: String...) -> SessionActivity {
            SessionActivity(
                state: .question,
                request: .questions([SessionQuestion(text, choices: choices)]))
        }
        func runs(_ tool: String, _ minutes: Int) -> SessionActivity {
            SessionActivity(
                state: .working,
                tool: ToolRun(tool, since: now - minutes * 60_000, isCommand: true))
        }
        func says(_ text: String) -> SessionActivity {
            SessionActivity(state: .finished, lastResponse: text)
        }
        rows = [
            row(
                1, "Gift cards at checkout", "checkout-api", 14, context: 58,
                asks("Shall I remove the old check now, or keep both for a week?")),
            row(
                2, "VAT report", "warehouse-sync", 9, context: 47,
                SessionActivity(
                    state: .approval,
                    request: .approval(.command("npm run migrate -- --only vat"), agent: nil))),
            row(
                3, "Refund retries", "checkout-api", 4, context: 74,
                asks(
                    "What should happen when a key is no longer valid?",
                    "Refuse it and say why", "Start again with a new key")),
            row(
                4, "Search suggestions", "storefront", 3, context: 41,
                says("The empty search page now suggests three categories.")),
            row(
                5, "Courier rates", "checkout-api", 12, context: 34,
                says("Rates now come from the courier, and the old table is gone.")),
            row(
                6, Self.open, "checkout-api", 3, context: 41, runs("npm test -- basket", 3)),
            row(7, "Browser tests", "storefront", 12, context: 30, runs("npm run e2e", 12)),
            row(8, "Price import", "warehouse-sync", 18, context: 22, runs("npm run import", 18)),
            row(9, "Card brands", "checkout-api", 31, context: 12, runs("npm run build", 31)),
            row(10, "Docs index", "docs", 44, context: 55, SessionActivity()),
            row(11, "Release tools", "platform-config", 62, context: 9, SessionActivity()),
            row(12, "Web shop upgrade", "storefront", 2_900, context: 34, .init(state: .parked)),
        ]
    }

    // One thing at a time, round and round: a question comes in, one in the middle gets answered, a
    // response comes in, somebody reads one, and an idle session goes back to work. After all five
    // there are as many of each as before.
    package mutating func next(now: Int) {
        defer { turn = (turn + 1) % 5 }
        let working = rows.firstIndex { $0.group == .working && $0.name != Self.open }
        switch turn {
        case 0:
            guard let working else { return }
            change(
                working,
                SessionActivity(
                    state: .question,
                    request: .questions([
                        SessionQuestion(
                            "Two tests rely on the old order of the lines. Which one is right?",
                            choices: ["The old order", "The new order"])
                    ])), now)
        case 1:
            let waiting = rows.filter { $0.group == .attention }.longestWaitFirst
            guard waiting.count > 1 else { return }
            change(waiting[1], SessionActivity(state: .working), now)
        case 2:
            guard let working else { return }
            change(
                working,
                SessionActivity(
                    state: .finished,
                    lastResponse:
                        "The new order of the lines is in place, and all 42 tests pass."), now)
        case 3:
            let oldest = rows.filter { $0.group == .newResponse }.newestFirst.last
            if let oldest { change(oldest, SessionActivity(), now) }
        default:
            guard let idle = rows.firstIndex(where: { $0.group == .idle }) else { return }
            change(
                idle,
                SessionActivity(
                    state: .working, tool: ToolRun("npm test", since: now, isCommand: true)), now)
        }
    }

    private mutating func change(_ row: SessionRow, _ activity: SessionActivity, _ now: Int) {
        guard let index = rows.firstIndex(where: { $0.sessionId == row.sessionId }) else { return }
        change(index, activity, now)
    }

    // It goes to the end, so another one has its turn next time.
    private mutating func change(_ index: Int, _ activity: SessionActivity, _ now: Int) {
        var row = rows.remove(at: index)
        row.show(activity, since: now)
        rows.append(row)
    }
}

extension SessionRow {
    // Another activity, with the state and the alert that go with it.
    fileprivate mutating func show(_ activity: SessionActivity, since: Int) {
        self.activity = activity
        self.activity.since = activity.state == nil ? nil : since
        self.activity.lastActivityAt = since
        lastActivity = since
        (state, alert) =
            switch activity.state {
            case .question, .approval: (.needsYou, .red(.prompt, since: since))
            case .error: (.error, .red(.error, since: since))
            case .finished: (.needsYou, .yellow(since: since))
            case .working, .waitingForAgents: (.working, .none)
            case .parked: (.parked, .none)
            case .interrupted, nil: (.idle, .none)
            }
    }
}
