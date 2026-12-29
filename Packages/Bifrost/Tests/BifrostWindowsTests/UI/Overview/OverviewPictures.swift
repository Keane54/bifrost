import AppKit
import BifrostChatTestSupport
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// Pictures of an Overview for somebody to look at, in .build/pictures of the package. They only run
// with BIFROST_PICTURES=1, and compare nothing.
@Suite(
    "Overview pictures", .serialized, .testTimeLimit, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
@MainActor
struct OverviewPictures {
    // After the longest movement, as the picture would else be of its start.
    private func save(_ p: OverviewParts, _ name: String) async throws {
        try await Task.sleep(for: .seconds(0.8))
        try save(p.body, name)
    }

    // On the black of the frame, so it shows where a panel has no ground of its own.
    private func save(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let ground = ThemeTokens.panelFocus(transparency: 0).nsColor
        let image = try #require(Snapshot.image(of: view, background: ground))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    private func parts(_ rows: [SessionRow], _ size: NSSize) async throws -> OverviewParts {
        try await OverviewParts(rows: rows, size: size) { model in
            guard rows.contains(where: { $0.group == .attention }) else { return }
            model.pulls = PullsWaiting(
                toReview: Set((0..<9).map(String.init)), failedChecks: ["a", "b"])
        }
    }

    // The small one, and as large as the tiles are in the design.
    private nonisolated static let sizes = [
        NSSize(width: 330, height: 620), NSSize(width: 429, height: 740),
        NSSize(width: 639, height: 740), NSSize(width: 859, height: 740),
        NSSize(width: 1290, height: 740),
    ]

    @Test(arguments: sizes)
    func tiles(_ size: NSSize) async throws {
        for (name, rows) in [
            ("busy", DemoSessions.busy), ("quiet", DemoSessions.quiet),
            ("forty", DemoSessions.forty), ("one", [DemoSessions.busy[0]]), ("none", []),
        ] {
            try save(try await parts(rows, size).body, "tiles-\(name)-\(Int(size.width))")
        }
    }

    @Test func aLargeTile() async throws {
        for (name, rows) in [("busy", DemoSessions.busy), ("forty", DemoSessions.forty)] {
            for kind in [TileKind.attention, .newResponse, .working, .pulls] {
                let p = try await parts(rows, NSSize(width: 639, height: 740))
                p.list.toggleLarge(kind)
                try await save(p, "large-\(name)-\(kind.rawValue)")
            }
        }
    }

    // The pointer on a row and on a heading, a selection, and what was just done.
    @Test func inUse() async throws {
        let p = try await parts(DemoSessions.busy, NSSize(width: 639, height: 740))
        p.hover("VAT report")
        try await save(p, "use-row")
        p.hover("Working")
        try await save(p, "use-heading")
        p.hover(nil)
        p.model.select(.row(DemoSessions.id("Refund retries")))
        await p.settle()
        try await save(p, "use-selected")
        p.list.focus()
        try await save(p, "use-keyboard")
        p.model.dismissSelected()
        p.model.mark(.pulls(.review))
        await p.settle()
        await waitUntil { !p.body.note.isHidden }
        try await save(p, "use-dismissed")
    }

    @Test func theCard() async throws {
        for name in [
            "Gift cards at checkout", "VAT report", "Refund retries", "Nightly export",
            "Courier rates", "Basket totals", "Web shop upgrade",
        ] {
            try await card(name, style: .tiles)
        }
        try await card("Refund retries", style: .tabs)
        try await card("Courier rates", style: .tabs)
    }

    // A question and an error while a card is open, and another response while somebody reads one.
    @Test func whatComesInUnderACard() async throws {
        for style in [OverviewStyle.tiles, .tabs] {
            try await card("Basket totals", style: style, as: "under-a-card") { p in
                let rows = Self.talking.map { row in
                    let activity: SessionActivity
                    switch row.name {
                    case "Stock count": activity = .testTwoQuestions(now: DetailsParts.now)
                    case "Card brands": activity = .testError(now: DetailsParts.now)
                    default: return row
                    }
                    var asks = overviewRow(1, row.name, activity, cwd: row.cwd)
                    asks.sessionId = row.sessionId
                    return asks
                }
                p.source.apply(rows: rows, error: nil)
            }
        }
        try await card("Courier rates", style: .tiles, as: "newer-response") { p in
            let scroll = Self.scroll(in: p.overviews.card)
            scroll?.contentView.scroll(to: NSPoint(x: 0, y: 120))
            scroll.map { $0.reflectScrolledClipView($0.contentView) }
            var rows = p.source.rows
            for index in rows.indices where rows[index].name == "Courier rates" {
                rows[index].activity.lastResponse = "The migration has run on staging."
                rows[index].activity.respondedAt = DetailsParts.now
                rows[index].activity.since = DetailsParts.now
            }
            p.source.apply(rows: rows, error: nil)
        }
    }

    private static func scroll(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scroll).first
    }

    // Beside Selected Item, as somebody has them both open.
    private func card(
        _ name: String, style: OverviewStyle, as file: String? = nil,
        then change: (DetailsParts) -> Void = { _ in }
    ) async throws {
        let p = try await DetailsParts(Self.talking, size: NSSize(width: 760, height: 660))
        defer { p.close() }
        p.overviews.model.overviewLook = OverviewLook(style: style)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1192, height: 660))
        p.window.setContentSize(content.frame.size)
        p.window.contentView = content
        p.window.actsAsKey = true
        let panel = try #require(p.part.body(for: .selectedItem))
        panel.frame = NSRect(x: 772, y: 0, width: 420, height: 660)
        let card = p.overviews.card
        card.frame = content.bounds
        for view in [p.overview, panel, card] { content.addSubview(view) }
        p.overview.frame = NSRect(x: 0, y: 0, width: 760, height: 660)
        p.source.history = [DemoSessions.id(name): Self.earlier]
        p.h.selection.selectedId = DemoSessions.id(name)
        await waitUntil { !p.overview.list.isHidden && p.overview.list.input != nil }
        p.overviews.model.showCard(in: p.overview.panel)
        await waitUntil {
            card.layoutSubtreeIfNeeded()
            return (card.card?.height ?? 0) > 0
        }
        try await Task.sleep(for: .seconds(0.8))
        let kind = style == .tabs ? "tab" : "card"
        if file != nil {
            change(p)
            try await Task.sleep(for: .seconds(0.8))
        }
        try save(content, "\(kind)-\(file ?? name.lowercased().replacing(" ", with: "-"))")
    }

    // Some of them have said something.
    private static var talking: [SessionRow] {
        DemoSessions.busy.map { row in
            var row = row
            let since = row.activity.since ?? row.lastActivity
            row.branch = row.name.lowercased().replacing(" ", with: "-")
            row.startedAt = DetailsParts.now - 160 * 60_000
            switch row.name {
            case "Gift cards at checkout":
                row.activity.lastResponse =
                    "The new voucher check is on the branch, next to the old one. Both give the "
                    + "same answer for every order of last month."
                row.activity.respondedAt = since
            case "Basket totals":
                row.activity.lastResponse =
                    "Each voucher is rounded by itself. I'll round once, at the end."
                row.activity.respondedAt = since - 18 * 60_000
            case "Courier rates":
                row.activity.lastResponse = longResponse
                row.activity.respondedAt = since
                row.activity.isResponseCut = true
            default: break
            }
            return row
        }
    }

    // What happened in the one that's selected.
    private static var earlier: [SessionEvent] {
        let agent = SessionAgent(id: "a", state: .finished, task: "Look for the old callers")
        return [
            SessionEvent(id: 3, at: DetailsParts.now - 48 * 60_000, kind: .finished, agent: agent),
            SessionEvent(
                id: 2, at: DetailsParts.now - 61 * 60_000, kind: .approval, text: "npm install"),
            SessionEvent(
                id: 1, at: DetailsParts.now - 75 * 60_000, kind: .finished,
                text: "The plan has four steps."),
        ]
    }

    private static let longResponse = """
        Rates now come from the courier, and the old table is gone.

        - The basket asks for a rate once an address is there.
        - A courier that doesn't answer in two seconds gives the rate of yesterday.
        - An order that's older than a week keeps the rate it had.

        ```ts
        const rate = await courier.rate(basket, address, { within: 2_000 })
          ?? yesterday.rate(address.region)
        ```

        | Region | Before | Now |
        |---|---|---|
        | North | 4.95 | 4.60 |
        | South | 4.95 | 5.10 |

        All 214 tests pass. `rates.ts` has the new code, and the migration still has to run on \
        staging. What I'd do next:

        1. Run the migration on staging, and look at one order of each region.
        2. Take the old table out of the nightly export.
        3. Tell the warehouse that a parcel over 20 kg has a rate of its own now, as the old table \
        never had one and somebody added it by hand.
        """
}
