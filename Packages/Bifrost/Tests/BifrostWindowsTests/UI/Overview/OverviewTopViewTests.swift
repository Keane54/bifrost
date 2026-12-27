import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostLook
@testable import BifrostWindows

// The lines above the table with the table under them: what arrives moves nothing, and the keys
// go through both.
@Suite("Overview above the table", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewTopViewTests {
    private static func rows(_ count: Int, asks: Set<Int> = [], now: Int) -> [SessionRow] {
        (1...count).map { number in
            var row = overviewRow(number, name: "row \(number)", state: .working, lastActivity: now)
            row.activity =
                asks.contains(number) ? .testQuestion(now: now) : .testWorking(now: now)
            return row
        }
    }

    private func parts(_ count: Int, asks: Set<Int> = []) async throws -> (OverviewParts, Int) {
        let now = TestWallClock().milliseconds
        return (try await OverviewParts(rows: Self.rows(count, asks: asks, now: now)), now)
    }

    @Test func aNewQuestionMovesNoRowSelectionOrFocus() async throws {
        let (p, now) = try await parts(40)
        p.rows.focus()
        let chosen = p.shownIDs[20]
        p.selection.selectedId = chosen
        await p.settle()
        let before = p.scrolled
        #expect(before.y > 0)
        p.source.apply(rows: Self.rows(40, asks: [3, 7], now: now), error: nil)
        await p.settle()
        #expect(p.rows.scrollView.topHeight > 0)
        expectEqual(p.scrolled, before)
        expectEqual(p.selection.selectedId, chosen)
        #expect(p.window.firstResponder === p.rows)
    }

    @Test func atTheTopANewQuestionShows() async throws {
        let (p, now) = try await parts(40)
        p.source.apply(rows: Self.rows(40, asks: [3], now: now), error: nil)
        await p.settle()
        let scroll = p.rows.scrollView
        #expect(scroll.topHeight > 0)
        expectEqual(scroll.topView?.frame.minY, 0)
        expectEqual(p.header.superview?.frame.minY, scroll.topHeight)
    }

    @Test func theHeaderStaysAtTheTopOfTheRows() async throws {
        let (p, _) = try await parts(40, asks: [1, 2])
        p.selection.selectedId = p.shownIDs[39]
        await p.settle()
        expectEqual(p.header.superview?.frame.minY, 0)
        // The columns can be wider than the panel, so only the height counts.
        let (shown, row) = (p.table.visibleRect, p.table.rect(ofRow: 39))
        #expect(shown.minY <= row.minY && shown.maxY >= row.maxY)
    }

    @Test func theArrowsGoThroughTheLinesAndTheRows() async throws {
        let (p, _) = try await parts(3, asks: [2])
        let asking = overviewRow(2).sessionId
        p.rows.focus()
        p.send("ArrowDown")
        expectEqual(p.model.spot, .ask(asking))
        expectEqual(p.selection.selectedId, asking)
        p.send("ArrowDown")
        #expect(p.model.spot == nil)
        expectEqual(p.selection.selectedId, p.shownIDs[0])
        p.send("ArrowUp")
        expectEqual(p.model.spot, .ask(asking))
    }

    // The answer was given elsewhere: the selection stays with the session, in its row.
    @Test func aQuestionThatGoesLeavesItsSessionSelected() async throws {
        let (p, now) = try await parts(3, asks: [2])
        let asking = overviewRow(2).sessionId
        p.model.select(.ask(asking))
        await p.settle()
        #expect(p.rows.input?.selected == nil)
        p.source.apply(rows: Self.rows(3, now: now), error: nil)
        await p.settle()
        #expect(p.model.spot == nil)
        expectEqual(p.selection.selectedId, asking)
        expectEqual(p.rows.input?.selected, asking)
    }

    // Each D takes one line and goes to the next, so a second one never clears them all.
    // On the heading it does.
    @Test func dismissTakesOneLineAtATime() async throws {
        let (p, now) = try await parts(3)
        p.source.recent = RecentActivity.test(now: now)
        p.source.apply(rows: Self.rows(3, now: now), error: nil)
        await waitUntil { p.model.top.recent != nil }
        p.rows.focus()
        p.selection.selectedId = p.shownIDs[1]
        p.model.select(.recent)
        p.model.select(.recentSession("vat-report"))
        p.send("d")
        expectEqual(p.model.top.recent?.sessions.map(\.id), ["stock-count", "search-copy"])
        expectEqual(p.model.spot, .recentSession("search-copy"))
        // The last line goes to the one before.
        p.send("d")
        expectEqual(p.model.top.recent?.sessions.map(\.id), ["stock-count"])
        expectEqual(p.model.spot, .recentSession("stock-count"))
        p.model.select(.recent)
        p.send("d")
        #expect(p.model.top.recent == nil)
        expectEqual(p.selection.selectedId, p.shownIDs[1])
    }

    // The arrows went to the lines from another row than the first time, so that's the one to go
    // back to, and not one from long ago.
    @Test func theLastLineGoesBackToTheRowItCameFrom() async throws {
        let (p, now) = try await parts(3)
        p.source.recent = RecentActivity.test(now: now)
        p.source.apply(rows: Self.rows(3, now: now), error: nil)
        await waitUntil { p.model.top.recent != nil }
        p.rows.focus()
        p.model.select(.row(p.shownIDs[1]))
        p.model.select(.recent)
        p.model.select(.row(p.shownIDs[2]))
        p.model.select(.recentSession("stock-count"))
        for _ in 0..<3 { p.send("d") }
        #expect(p.model.top.recent == nil)
        expectEqual(p.selection.selectedId, p.shownIDs[2])
    }

    // N selects it all the same, as the session keys and Selected Item work on it.
    @Test func anAlertThatNoTabShowsSaysSo() async throws {
        let (p, now) = try await parts(2)
        var rows = Self.rows(2, now: now)
        rows[1].state = .needsYou
        rows[1].alert = .yellow(since: now)
        p.source.apply(rows: rows, error: nil)
        p.model.selectNextAlert(OverviewParts.panelID)
        expectEqual(p.selection.selectedId, rows[1].sessionId)
        #expect(p.model.noticeText == nil)
        for tab in p.config.tabs {
            p.update(
                .setFilter(
                    tab.id,
                    TabFilter(states: [.parked], kinds: [], boxOnly: false, watchedOnly: false)))
        }
        p.selection.selectedId = nil
        p.model.selectNextAlert(OverviewParts.panelID)
        expectEqual(p.selection.selectedId, rows[1].sessionId)
        expectEqual(p.model.noticeText, "No tab shows row 2.")
    }

    // The key goes to the Overview in front, and the button to the one it's in.
    @Test func backToOverviewGoesToItsOwnRows() async throws {
        let (p, _) = try await parts(2)
        let other = panel("overview:2")
        p.layout.apply(.open(other))
        let body = try #require(p.panels.body(for: other) as? OverviewPanel)
        p.content.addSubview(body, positioned: .below, relativeTo: p.body)
        _ = p.window.makeFirstResponder(nil)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.body.keyLine.shows(p.model)
        }
        let back = try #require(p.body.keyLine.buttons.first)
        expectEqual(back.face.hint.slot?.command, .focusOverview)
        back.performClick(nil)
        #expect(p.window.firstResponder === p.rows)
        expectEqual(p.layout.layout.topFrame?.active, OverviewParts.panelID)
    }

    // A session that ended in the middle of a turn shows in the All tab with its error, and
    // Dismiss tells the registry that the user has seen it.
    @Test func dismissTakesTheErrorOffASessionThatEnded() async throws {
        let (p, now) = try await parts(2)
        var rows = Self.rows(2, now: now)
        rows[0].state = .parked
        rows[0].activity = .testError(now: now)
        rows[1].state = .parked
        rows[1].activity = SessionActivity(state: .parked)
        p.source.apply(rows: rows, error: nil)
        await p.settle()
        expectEqual(p.shownIDs, [rows[0].sessionId])
        p.rows.focus()
        p.model.select(.row(rows[0].sessionId))
        expectEqual(
            p.model.hintSubject,
            .session(hasAgents: false, canMessage: false, canOpen: false, canDismiss: true))
        p.send("d")
        expectEqual(p.source.dismissedEnds, [rows[0].sessionId])
        p.model.select(.row(rows[1].sessionId))
        p.send("d")
        expectEqual(p.source.dismissedEnds, [rows[0].sessionId])
    }

    // MARK: - The buttons

    // Everything a key or a click at the bottom could change.
    private struct Outcome: Equatable {
        var spot: OverviewSpot?
        var selected: String?
        var open: Set<String>
        var recent: [String]?
        var calls: [String]
        var dismissed: [String]
        var config: OverviewConfig
        var notice: String?
        var hasRowsFocus: Bool
    }

    // The outcome of pressing each hint's own key, or of clicking the hint.
    private func outcomes(_ subject: OverviewSpot?, click: Bool) async throws -> [Outcome] {
        let now = TestWallClock().milliseconds
        var rows = Self.rows(4, asks: [1], now: now)
        rows[1].activity = .testAgents(now: now)
        rows[2].state = .parked
        rows[2].activity = .testError(now: now)
        rows[3].state = .needsYou
        rows[3].alert = .yellow(since: now)
        var outcomes: [Outcome] = []
        var place = 0
        while true {
            let p = try await OverviewParts(rows: rows, size: NSSize(width: 1000, height: 600))
            let calls = OverviewSinks()
            p.model.showAgents = { calls.opened.append("agents " + $0) }
            p.model.openPulls = { calls.opened.append("pulls") }
            p.model.open = { calls.opened.append("open " + $0) }
            p.model.pulls = PullsWaiting(toReview: 1, failedChecks: 0)
            p.source.recent = RecentActivity.test(now: now)
            p.rows.focus()
            if let subject { p.model.select(subject) }
            await p.settle()
            await waitUntil {
                p.body.layoutSubtreeIfNeeded()
                return p.body.keyLine.shows(p.model)
            }
            let buttons = p.body.keyLine.buttons.filter { $0.face.hint.slot != nil }
            guard place < buttons.count else { return outcomes }
            let button = buttons[place]
            let slot = try #require(button.face.hint.slot)
            if click {
                expectEqual(button.accessibilityRole(), .button)
                let middle = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
                let parent = try #require(button.superview)
                let above = try #require(parent.superview)
                #expect(parent.hitTest(above.convert(middle, from: button)) === button)
                #expect(!button.acceptsFirstResponder)
                button.performClick(nil)
            } else {
                p.commands.run(slot)
            }
            outcomes.append(
                Outcome(
                    spot: p.model.spot, selected: p.selection.selectedId, open: p.model.openRecent,
                    recent: p.model.top.recent?.sessions.map(\.id), calls: calls.opened,
                    dismissed: p.source.dismissedEnds, config: p.config,
                    notice: p.model.noticeText,
                    hasRowsFocus: p.window.firstResponder === p.rows))
            place += 1
        }
    }

    @Test(arguments: [
        nil, .ask(overviewID(1)), .pulls, .recent, .recentSession("vat-report"),
        .row(overviewID(2)), .row(overviewID(3)),
    ] as [OverviewSpot?])
    func aClickOnAHintDoesWhatItsKeyDoes(_ subject: OverviewSpot?) async throws {
        let clicked = try await outcomes(subject, click: true)
        let pressed = try await outcomes(subject, click: false)
        #expect(!clicked.isEmpty)
        expectEqual(clicked, pressed)
        expectEqual(clicked.map(\.hasRowsFocus), clicked.map { _ in true })
    }

    @Test func aNarrowLineKeepsTheHintsWithNoOtherButton() async throws {
        let (p, now) = try await parts(1)
        p.source.recent = RecentActivity.test(now: now)
        p.rows.focus()
        p.model.select(.recentSession("vat-report"))
        await waitUntil { p.body.keyLine.shows(p.model) }
        expectEqual(p.body.keyLine.fitting(230).map(\.text), ["Dismiss", "Next alert"])
    }

    // A real click, as the button stands over the heading, which a click selects.
    @Test func dismissAllClearsTheRecentActivityAndNothingElse() async throws {
        let (p, now) = try await parts(3)
        p.source.recent = RecentActivity.test(now: now)
        p.selection.selectedId = p.shownIDs[1]
        await waitUntil { p.rows.input?.top.recent != nil }
        await p.settle()
        let window = SnapshotWindow(
            contentRect: p.body.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        p.body.removeFromSuperview()
        window.contentView = p.body
        let clicks = try RealClicks(window)
        defer { clicks.close() }
        p.body.layoutSubtreeIfNeeded()
        let heading = try #require(p.rows.topView.place(of: .recent))
        let button = NSPoint(x: heading.maxX - 40, y: heading.midY)
        try clicks.send(.leftMouseDown, at: button, in: p.rows.topView)
        try clicks.send(.leftMouseUp, at: button, in: p.rows.topView)
        await waitUntil { p.model.top.recent == nil }
        #expect(p.model.spot == nil)
        expectEqual(p.selection.selectedId, p.shownIDs[1])
    }

    // One session's news redraws its own line, whatever else is there.
    @Test func aChangeDrawsOnlyItsOwnLines() async throws {
        let (p, now) = try await parts(40, asks: Set(1...15))
        let before = p.rows.topView.made
        var rows = Self.rows(40, asks: Set(1...15), now: now)
        rows[4].activity.request = .questions([SessionQuestion("Another one?", choices: [])])
        p.source.apply(rows: rows, error: nil)
        await p.settle()
        expectEqual(p.rows.topView.made - before, 1)
        rows[30].activity = .testLongTool(now: now)
        p.source.apply(rows: rows, error: nil)
        await p.settle()
        expectEqual(p.rows.topView.made - before, 1)
    }

    // The scroll bar that a Mac with a mouse shows has a width of its own, and it comes once there
    // are more rows than fit. The lines are drawn again beside it then, and not at the next news.
    @Test func theLinesMakeRoomForAWideScrollBar() async throws {
        let (p, now) = try await parts(2, asks: [1])
        let scroll = p.rows.scrollView
        scroll.scrollerStyle = .legacy
        scroll.tile()
        let all = p.rows.bounds.width
        func widths() -> [CGFloat] { p.rows.topView.subviews.map(\.frame.width) }
        expectEqual(widths(), [all, all])
        p.source.apply(rows: Self.rows(40, asks: [1], now: now), error: nil)
        await p.settle()
        #expect(scroll.shownWidth < all)
        expectEqual(widths(), [scroll.shownWidth, scroll.shownWidth])
        scroll.scrollerStyle = .overlay
        scroll.tile()
        expectEqual(widths(), [all, all])
    }

    @Test func aLongCommandKeepsItsTime() async throws {
        let (p, now) = try await parts(1)
        var row = Self.rows(1, now: now)[0]
        row.activity.tool = ToolRun(
            String(repeating: "npm test -- basket ", count: 8), since: now - 34 * 60_000,
            isCommand: true)
        p.source.apply(rows: [row], error: nil)
        await p.settle()
        let cell = try #require(
            p.table.view(atColumn: p.columnIndex(.state), row: 0, makeIfNecessary: false)
                as? OverviewTextCell)
        cell.layoutSubtreeIfNeeded()
        let text = cell.label.stringValue
        #expect(text.contains("…, "), "\(text)")
        #expect(text.contains("34 min"), "\(text)")
        // In a column with hardly any room the command goes, and the tooltip still has it all.
        cell.frame.size.width = 150
        cell.needsLayout = true
        cell.layoutSubtreeIfNeeded()
        expectEqual(cell.label.stringValue, "Working, 34 min")
        let tooltip = CellContent.of(row, .state, now: now).tooltip
        expectEqual(tooltip, ActivityWords.of(row, now: now).text)
    }
}

private func overviewID(_ number: Int) -> String {
    String(format: "5a0e%04d-0000-4000-8000-000000000000", number)
}

extension KeyHintLine {
    // It has the hints of now, after the change of the model got to it.
    fileprivate func shows(_ model: OverviewModel) -> Bool {
        let hints = KeyHints.hints(model.hintSubject, keys: model.keys, hasKeyboard: hasKeyboard)
        layoutSubtreeIfNeeded()
        return fitting(10_000) == hints
    }
}
