import AppKit
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// Pictures of a list for somebody to look at, in .build/pictures of the package. They only run with
// BIFROST_PICTURES=1, and compare nothing.
@Suite(
    "Overview pictures", .serialized, .testTimeLimit, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
@MainActor
struct OverviewPictures {
    private static let now = TestWallClock().milliseconds

    // A busy afternoon in a made-up web shop: something in every group.
    static var busy: [SessionRow] {
        func activity(
            _ state: SessionActivity.State, _ minutes: Int, response: String? = nil,
            tool: String? = nil, request: SessionRequest? = nil, problem: String? = nil
        ) -> SessionActivity {
            let since = now - minutes * 60_000
            return SessionActivity(
                state: state, since: since, lastActivityAt: since,
                tool: tool.map { ToolRun($0, since: since, isCommand: true) }, request: request,
                problem: problem, lastResponse: response)
        }
        let rate = "Rates now come from the courier, and the old table is gone. The tests pass."
        let question = SessionQuestion(
            "Shall I remove the old check now, or keep both for a week?",
            choices: ["Remove", "Keep"])
        let all: [(String, String, Double, SessionActivity)] = [
            (
                "gift-cards", "checkout-api", 58,
                activity(.question, 14, request: .questions([question]))
            ),
            (
                "vat-report", "warehouse-sync", 47,
                activity(
                    .approval, 3,
                    request: .approval(
                        .command("psql \"$LEDGER_URL\" -f migrations/0042_fix.sql"), agent: nil))
            ),
            (
                "ledger", "checkout-api", 34,
                activity(
                    .error, 190, problem: "The connection closed before the response was complete.")
            ),
            (
                "api-errors", "storefront", 34,
                activity(
                    .finished, 18,
                    response:
                        "The storefront got a **500** because two services name the same field.")
            ),
            (
                "spring-release", "platform-config", 82,
                activity(.finished, 70, response: "## Ready\n\n- The banner\n- The prices")
            ),
            ("courier-rates", "storefront", 34, activity(.finished, 80, response: rate)),
            ("basket", "checkout-api", 22, activity(.working, 2, tool: "npm test -- basket")),
            ("card-brand", "platform-config", 9, activity(.working, 1, tool: "git rebase main")),
            ("csv-import", "warehouse-sync", 33, activity(.working, 3, tool: "npm test -- csv")),
            ("e2e", "storefront", 83, activity(.working, 34, tool: "npm run e2e")),
            ("stock-count", "warehouse-sync", 41, .testAgents(now: now)),
            ("search-copy", "storefront", 34, SessionActivity()),
            ("a-rather-long-session-name", "a-rather-long-project-name", 12, SessionActivity()),
            ("old-prices", "storefront", 0, SessionActivity(state: .parked)),
        ]
        return all.enumerated().map { number, item in
            let (name, project, context, activity) = item
            var row = overviewRow(number, name, activity, cwd: "/work/demo/\(project)")
            if activity.state == nil { row.activity.lastActivityAt = now - 26 * 3_600_000 }
            row.lastActivity = activity.since ?? now - 26 * 3_600_000
            row.usage = context == 0 ? nil : LiveUsage(contextPercent: context)
            row.branch = "feat/\(name)"
            if name == "courier-rates" { row.watch = RowWatch(colour: .amber, order: 0) }
            if name == "search-copy" { row.isDismissed = false }
            return row
        }
    }

    // Without Live details most rows have few words, and the names are the long part.
    static var quiet: [SessionRow] {
        let approval = SessionActivity.State.approval
        let all: [(String, String, Double, SessionActivity.State?, Int, WatchColour?)] = [
            ("Collection points in the checkout", "storefront-app", 71, approval, 4, .amber),
            ("Which address lookup to keep", "storefront", 12, .question, 4, nil),
            ("Stock test fails on Mondays", "warehouse-sync", 22, .question, 2, nil),
            ("Nightly export runs out of memory", "platform-config", 54, .error, 4, .red),
            ("Refund retries", "checkout-api", 38, .finished, 3, .green),
            ("Count the stock", "warehouse-sync-jobs", 46, .finished, 4, nil),
            ("Browser tests before the release", "storefront", 17, .working, 4, nil),
            ("Reading the old invoices", "checkout-api-refunds", 9, .working, 4, nil),
            ("Tidy the old invoices", "checkout-api", 29, nil, 4, nil),
            ("Old prices", "storefront", 0, .parked, 4, nil),
        ]
        return all.enumerated().map { number, item in
            let (name, project, context, state, minutes, watch) = item
            let since = now - minutes * 60_000
            let activity = SessionActivity(state: state, since: since, lastActivityAt: since)
            var row = overviewRow(number, name, activity, cwd: "/work/demo/\(project)")
            row.usage = context == 0 ? nil : LiveUsage(contextPercent: context)
            row.watch = watch.map { RowWatch(colour: $0, order: number) }
            return row
        }
    }

    // On the black of the frame, so it shows where a panel has no ground of its own.
    private func save(_ p: OverviewParts, _ name: String) throws {
        p.body.layoutSubtreeIfNeeded()
        let ground = ThemeTokens.panelFocus(transparency: 0).nsColor
        let image = try #require(Snapshot.image(of: p.body, background: ground))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    private func parts(_ rows: [SessionRow], _ width: CGFloat) async throws -> OverviewParts {
        let p = try await OverviewParts(rows: rows, size: NSSize(width: width, height: 740))
        p.rows.focus()
        return p
    }

    private nonisolated static let widths = [370, 560, 685, 880]

    // The pointer on a row of each kind that has buttons.
    @Test(arguments: widths)
    func fewWords(_ width: Int) async throws {
        let p = try await parts(Self.quiet, CGFloat(width))
        p.model.pulls = PullsWaiting(
            toReview: Set((0..<9).map(String.init)), failedChecks: ["a", "b"])
        await p.settle()
        try save(p, "quiet-\(width)")
        p.click("Stock test fails on Mondays")
        await p.settle()
        for (name, picture) in [
            ("Collection points in the checkout", "approval"),
            ("Which address lookup to keep", "question"), ("Pull requests", "pulls"),
            ("Nightly export runs out of memory", "error"), ("Refund retries", "response"),
        ] {
            p.hover(name)
            try save(p, "quiet-\(width)-\(picture)")
        }
        p.hover(nil)
        p.model.mark(.dismiss, [Self.quiet[0].sessionId, Self.quiet[2].sessionId])
        p.model.mark(.pulls, in: OverviewParts.panelID)
        p.model.toggleFold(OverviewParts.panelID, .dismissed)
        #expect(p.window.makeFirstResponder(nil))
        await p.settle()
        p.hover("Collection points in the checkout")
        try save(p, "quiet-\(width)-dismissed")
    }

    @Test(arguments: widths)
    func pictures(_ width: Int) async throws {
        let size = CGFloat(width)
        var p = try await parts(Self.busy, size)
        p.model.pulls = PullsWaiting(toReview: ["a", "b", "c"], failedChecks: ["d"])
        p.model.starting = {
            [StartingSession(id: 1, name: "postage-rules", cwd: "/work/demo/storefront")]
        }
        p.click("gift-cards")
        await p.settle()
        try save(p, "overview-\(width)-busy")
        // Under the pointer, first a question and then a response.
        p.hover("vat-report")
        try save(p, "overview-\(width)-pointer")
        p.hover("api-errors")
        try save(p, "overview-\(width)-response")
        p.hover("New responses")
        try save(p, "overview-\(width)-heading")
        p.hover(nil)
        // One dismissed, with its group open, and the note at the bottom.
        p.send("d")
        p.model.mark(.pulls, in: OverviewParts.panelID)
        p.model.toggleFold(OverviewParts.panelID, .dismissed)
        p.model.toggleFold(OverviewParts.panelID, .working)
        p.model.toggleFold(OverviewParts.panelID, .parked)
        await p.settle()
        p.rows.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        try save(p, "overview-\(width)-dismissed")
        p = try await parts([], size)
        try save(p, "overview-\(width)-empty")
        p = try await parts([Self.busy[6]], size)
        try save(p, "overview-\(width)-one")
        let forty = (0..<40).map { number in
            var row = Self.busy[number % 14]
            row.sessionId = overviewRow(number).sessionId
            row.name += " \(number)"
            return row
        }
        p = try await parts(forty, size)
        p.rows.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 500))
        try save(p, "overview-\(width)-forty")
    }
}
