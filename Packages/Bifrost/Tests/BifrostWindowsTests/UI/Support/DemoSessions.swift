import BifrostSessions
import Foundation

@testable import BifrostWindows

// The sessions of a made-up web shop, for the pictures and the snapshots of an Overview.
@MainActor
enum DemoSessions {
    // 15 sessions on a busy afternoon.
    static var busy: [SessionRow] {
        rows(waiting: 4, responses: 3, working: 5, idle: 2) + [parked]
    }

    // Nothing waits for anybody.
    static var quiet: [SessionRow] {
        rows(waiting: 0, responses: 0, working: 5, idle: 3) + [parked]
    }

    static var forty: [SessionRow] { rows(waiting: 7, responses: 9, working: 15, idle: 9) }

    static func id(_ name: String) -> String {
        forty.first { $0.name == name }?.sessionId ?? parked.sessionId
    }

    private static let now = TestWallClock().milliseconds
    private static let projects = [
        "storefront", "checkout-api", "warehouse-sync", "platform-config",
    ]
    private static let minutes = [3, 12, 18, 31, 44, 62, 74, 95, 130, 3, 5, 1, 8, 2, 6]
    private static let contexts = [41.0, 34, 82, 22, 12, 55, 30, 9, 64]

    private static func question(_ text: String, _ choices: [String] = []) -> SessionRequest {
        .questions([SessionQuestion(text, choices: choices)])
    }

    private static func command(_ text: String) -> SessionRequest {
        .approval(.command(text), agent: nil)
    }

    private struct Waiting {
        var name: String
        var project: Int
        var minutes: Int
        var context = 34.0
        var request: SessionRequest?
        var problem: String?
    }

    private static let waiting = [
        Waiting(
            name: "Gift cards at checkout", project: 1, minutes: 14, context: 58,
            request: question("Shall I remove the old check now, or keep both for a week?")),
        Waiting(
            name: "VAT report", project: 2, minutes: 9, context: 47,
            request: command("psql \"$LEDGER_URL\" -f migrations/0042_fix_rounding.sql")),
        Waiting(
            name: "Refund retries", project: 1, minutes: 4, context: 74,
            request: question(
                "Somebody can press Retry a day later, when the first key is no longer valid. "
                    + "What should happen then?",
                ["Refuse it and say why", "Start again with a new key", "Keep keys for a week"])),
        Waiting(
            name: "Nightly export", project: 3, minutes: 3,
            problem: "The connection closed before the response was complete."),
        Waiting(
            name: "Stock test fails", project: 2, minutes: 2,
            request: question(
                "Which stock should the test start from?",
                ["The stock of last night", "An empty warehouse"])),
        Waiting(
            name: "Collection points", project: 0, minutes: 2,
            request: command("npx playwright test e2e/collection-points.spec.ts")),
        Waiting(
            name: "Address lookup", project: 0, minutes: 1,
            request: question("Which address should the label show?", ["Billing", "Delivery"])),
    ]
    private static let responses = [
        "Search suggestions", "Courier rates", "Spring release", "Order history",
        "Email receipts", "Cookie banner", "Login copy", "Postcode lookup", "Web fonts",
    ]
    private static let work = [
        "Basket totals", "Browser tests", "Price import", "Card brands", "Stock count",
        "Delivery slots", "Invoice PDF", "Tax table", "Feature flags", "Queue depth",
        "CSV import", "Points map", "Theme tokens", "Image sizes", "Scanner build",
    ]
    private static let idle = [
        "Docs index", "Release tools", "Old invoices", "Sitemap", "Voucher rounding",
        "Label printer", "Refund mail", "Basket labels", "Search index",
    ]
    private static let texts = [
        "The empty search page now suggests three categories, and the tests pass.",
        "Rates now come from the courier, and the old table is gone.",
        "Refunds and collection points are ready, the export needs more memory.",
    ]
    private static let tools = [
        "npm test -- basket", "npm run e2e", "Read 2025-12-east.csv", "git rebase main",
        "npm run build",
    ]

    private static func rows(waiting: Int, responses: Int, working: Int, idle: Int)
        -> [SessionRow]
    {
        Self.waiting.prefix(waiting).enumerated().map { place, item in
            let state: SessionActivity.State =
                switch item.request {
                case .questions: .question
                case .approval, .several: .approval
                case nil: .error
                }
            return row(
                place, item.name, item.project, item.minutes, item.context,
                SessionActivity(
                    state: state, request: item.request, problem: item.problem))
        }
            + others(Self.responses, responses, from: 100, project: 0) { place in
                SessionActivity(state: .finished, lastResponse: texts[place % 3])
            }
            + others(work, working, from: 200, project: 1) { place in
                SessionActivity(
                    state: .working,
                    tool: ToolRun(
                        tools[place % 5], since: now - minutes[place] * 60_000, isCommand: true))
            }
            + others(Self.idle, idle, from: 300, project: 2) { _ in SessionActivity() }
    }

    private static var parked: SessionRow {
        row(400, "Web shop upgrade", 0, 2900, 34, SessionActivity(state: .parked))
    }

    private static func others(
        _ names: [String], _ count: Int, from number: Int, project: Int,
        _ activity: (Int) -> SessionActivity
    ) -> [SessionRow] {
        names.prefix(count).enumerated().map { place, name in
            row(
                number + place, name, place + project, minutes[place], contexts[place % 9],
                activity(place))
        }
    }

    private static func row(
        _ number: Int, _ name: String, _ project: Int, _ minutes: Int, _ context: Double,
        _ activity: SessionActivity
    ) -> SessionRow {
        let since = now - minutes * 60_000
        var activity = activity
        activity.lastActivityAt = since
        if activity.state != nil { activity.since = since }
        var row = overviewRow(
            number, name, activity, cwd: "/work/demo/\(projects[project % projects.count])")
        row.lastActivity = since
        row.usage = LiveUsage(contextPercent: context)
        if name == "Courier rates" { row.watch = RowWatch(colour: .amber, order: 0) }
        return row
    }
}
