import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostTestSupport
import Foundation
import Observation
import Testing

@testable import BifrostLook
@testable import BifrostSessions

// The Event log panel (docs/behaviour/panels.md, The Event log panel): the rows, the
// filters, the empty texts, the details, the place that stays, the links into the log, and at most
// one update of the table each 250 ms. The log runs on a manual clock.

// The state of Live details for a test.
@MainActor
@Observable
private final class TestLive {
    var on = false
}

// The Event log body in a window that is never ordered front, with the rows of the test in the
// session list. The Interface scale is 100, so one layout unit is one point.
@MainActor
private final class ShownEventLog {
    let clock = ManualClock()
    let model: EventLogModel
    let source = FakeRowSource()
    let sessions: SessionListModel
    let live = TestLive()
    let panels: EventLogPanels
    let body: EventLogPanel
    let window: NSWindow

    init(
        rows: [SessionRow] = [], max: Int = EventLog.max, level: LogFilter.Level = .everything
    ) async {
        UITestApp.prepare()
        model = EventLogModel(
            clock: clock, now: { Date(timeIntervalSince1970: 1_800_000_000) }, max: max)
        sessions = SessionListModel.reading(source)
        source.apply(rows: rows, error: nil)
        let live = live
        panels = EventLogPanels(
            model: model, sessions: sessions, liveOn: { live.on },
            metrics: { CanvasMetrics(interfaceScale: 100) })
        guard let body = panels.body(for: .eventLog) as? EventLogPanel else {
            preconditionFailure("The Event log part gives no Event log body.")
        }
        self.body = body
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        window.contentView = content
        body.frame = content.bounds
        body.autoresizingMask = [.width, .height]
        content.addSubview(body)
        // Most tests look at events, which a panel leaves out at first.
        if level != .problems { body.choose(LogFilter(level: level)) }
        await settle()
    }

    isolated deinit {
        model.stop()
    }

    var rows: EventLogRowsView { body.rows }
    var table: EventLogTable { body.rows.table }
    var reloads: Int { body.rows.reloads }

    // Wait until the body shows the values of now.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil(sourceLocation: sourceLocation) { [self] in
            var known: [String: String] = [:]
            let names = LogView.names(sessions.rows, known: &known)
            return body.state
                == EventLogState(
                    entries: model.entries, names: names, liveOn: live.on, asked: model.asked,
                    metrics: CanvasMetrics(interfaceScale: 100))
        }
        body.layoutSubtreeIfNeeded()
    }

    // Move the clock by one gap of the batcher, so the entries that wait go to the panel.
    func flush() async {
        await clock.waitForSleepers(1)
        clock.advance(by: EventBatcher.gap)
        await waitUntil { [self] in model.entries == logEntries }
        await settle()
    }

    // The entries of the log now, also the ones that wait for the batcher. The model shows
    // them after the next gap.
    var logEntries: [LogEntry] = []

    func append(_ events: [HookEvent], expected: [LogEntry]) {
        model.append(events)
        logEntries = expected
    }

    // The cell of a row of the table, laid out.
    func cell(_ row: Int) -> EventLogCell? {
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? EventLogCell
        cell?.layoutSubtreeIfNeeded()
        return cell
    }

    // The titles of the menu of sessions and pull requests. A line in it has an empty title.
    var menuTitles: [String] { body.aboutMenu.itemTitles }

    // Choose the item at a place of a menu, as a person does.
    func pick(_ menu: LogMenu, _ index: Int) {
        menu.selectItem(at: index)
        menu.sendAction(menu.action, to: menu.target)
    }

    // The rows that can be seen, from the top.
    var top: CGFloat { rows.scrollView.contentView.bounds.minY }
}

private func event(_ at: Int, _ session: String, _ name: HookEventName = .stop) -> HookEvent {
    HookEvent(name, session, at: at)
}

private let refresh = LogTask(.github, "Checking GitHub")
private let refreshFailed = LogRecord(
    refresh, .warning, fault: .outside, "Bifrost couldn't check GitHub.",
    why: "GitHub didn't answer in time.")
private let approve = LogTask(.github, "Approving", about: .pr("a/b#7"))
private let approveFailed = LogRecord(
    approve, fault: .outside, "GitHub didn't take the approval of a/b#7.",
    setting: "github", detail: "gh: 422")

@MainActor
@Suite("event log panel")
struct EventLogPanelTests {
    @Test func theTextsOfAnEmptyLog() async {
        let shown = await ShownEventLog(level: .problems)
        #expect(shown.rows.isHidden && !shown.body.emptyText.isHidden)
        expectEqual(shown.body.emptyText.stringValue, "No problems")
        #expect(shown.body.hintButton.isHidden)
        expectEqual(shown.body.countLabel.stringValue, "0 problems")
        // Events only come with Live details.
        shown.body.choose(LogFilter(level: .everything))
        expectEqual(
            shown.body.emptyText.stringValue,
            "Session activity requires Live details.")
        var opened = 0
        shown.body.links.openLiveDetails = { opened += 1 }
        #expect(!shown.body.hintButton.isHidden)
        shown.body.hintButton.performClick(nil)
        expectEqual(opened, 1)
        shown.live.on = true
        await shown.settle()
        expectEqual(shown.body.emptyText.stringValue, "No events yet.")
        #expect(shown.body.hintButton.isHidden)
        shown.body.choose(LogFilter(level: .activity))
        expectEqual(shown.body.emptyText.stringValue, "No events yet.")
        shown.body.choose(LogFilter(level: .everything, search: "x"))
        expectEqual(shown.body.emptyText.stringValue, "No results")
        shown.body.choose(LogFilter(level: .everything))
        shown.model.line("Hello.")
        await shown.settle()
        #expect(shown.body.emptyText.isHidden && !shown.rows.isHidden)
        expectEqual(shown.body.countLabel.stringValue, "1 event")
    }

    @Test func aBurstOf20000EventsGivesAtMostOneTableUpdateEach250ms() async {
        let shown = await ShownEventLog(rows: [SessionRow.test(sessionId: "s1", name: "alpha")])
        let start = shown.reloads
        for i in 1...20_000 { shown.model.append([event(i, "s1", .postToolUse)]) }
        await shown.settle()
        // The first event goes at once. The others wait for the end of the gap.
        expectEqual(shown.reloads, start + 1)
        expectEqual(shown.table.numberOfRows, 1)
        await shown.clock.waitForSleepers(1)
        shown.clock.advance(by: .milliseconds(249))
        // The timer of the gap still sleeps, so no batch can come.
        expectEqual(shown.clock.sleeperCount, 1)
        expectEqual(shown.reloads, start + 1)
        shown.clock.advance(by: .milliseconds(1))
        await waitUntil { shown.table.numberOfRows == 5000 }
        await shown.settle()
        expectEqual(shown.reloads, start + 2)
        // The newest first.
        expectEqual(shown.rows.entry(atRow: 0)?.seq, 20_000)
        expectEqual(shown.rows.entry(atRow: 4999)?.seq, 15_001)
        expectEqual(shown.body.countLabel.stringValue, "5000 events")
        // Five more bursts, one in each gap: one update for each gap.
        for round in 1...5 {
            for i in 1...1000 { shown.model.append([event(i, "s1", .postToolUse)]) }
            await shown.clock.waitForSleepers(1)
            shown.clock.advance(by: EventBatcher.gap)
            let last = 20_000 + round * 1000
            await waitUntil { shown.rows.entry(atRow: 0)?.seq == last }
            await shown.settle()
            expectEqual(shown.reloads, start + 2 + round)
        }
    }

    // A row changes at each event of its session. A change that keeps the names of the rows
    // gives the table no work.
    @Test func aChangeOfARowThatKeepsItsNameDoesNotReloadTheTable() async {
        let row = SessionRow.test(sessionId: "s1", name: "alpha")
        let shown = await ShownEventLog(rows: [row])
        shown.model.append([event(1, "s1")])
        await shown.settle()
        let reloads = shown.reloads
        for i in 0..<50 {
            var changed = row
            changed.state = i.isMultiple(of: 2) ? .working : .idle
            changed.lastActivity = i
            shown.source.apply(rows: [changed], error: nil)
        }
        await shown.settle()
        expectEqual(shown.reloads, reloads)
        // A new name changes the label of the session.
        var renamed = row
        renamed.name = "beta"
        shown.source.apply(rows: [renamed], error: nil)
        await shown.settle()
        expectEqual(shown.reloads, reloads + 1)
        expectEqual(shown.cell(0)?.session.stringValue, "beta")
    }

    // The panel starts with what went wrong. The menus and the search narrow it down together,
    // and what's chosen is still there when the panel opens again.
    @Test func theFiltersWorkTogether() async throws {
        let shown = await ShownEventLog(
            rows: [SessionRow.test(sessionId: "s1", name: "alpha")], level: .problems)
        shown.model.append([event(1, "s1", .preToolUse)])
        shown.model.record(refreshFailed)
        shown.model.record(approveFailed)
        shown.model.append([HookEvent(.stopFailure, "s1", at: 2, reason: "rate_limit")])
        await shown.clock.waitForSleepers(1)
        shown.clock.advance(by: EventBatcher.gap)
        await waitUntil { shown.table.numberOfRows == 3 }
        expectEqual(
            shown.body.levelMenu.itemTitles, ["Everything", "Activity", "Problems", "Errors"])
        expectEqual(shown.body.countLabel.stringValue, "3 problems")
        shown.pick(shown.body.levelMenu, 1)
        expectEqual(shown.table.numberOfRows, 1)
        expectEqual(shown.cell(0)?.text.stringValue, "Error, You've reached a usage limit.")
        shown.pick(shown.body.levelMenu, 3)
        expectEqual(shown.table.numberOfRows, 2)
        shown.pick(shown.body.sourceMenu, 1)
        expectEqual(shown.body.sourceMenu.selectedItem?.title, "GitHub and pull requests")
        expectEqual(shown.rows.shown.map(\.record?.task), [approve])
        expectEqual(shown.body.countLabel.stringValue, "1 error")
        expectEqual(shown.menuTitles, ["Any session or PR", "", "alpha", "", "a/b#7"])
        shown.pick(shown.body.sourceMenu, 0)
        shown.pick(shown.body.aboutMenu, 2)
        expectEqual(shown.body.filter, LogFilter(level: .errors, about: .session("s1")))
        // A failed turn is a record about its session.
        expectEqual(shown.rows.shown.map(\.about), [.session("s1")])
        // A new body, as after a close of the panel.
        shown.panels.releaseBody(for: .eventLog)
        let again = try #require(shown.panels.body(for: .eventLog) as? EventLogPanel)
        expectEqual(again.filter, shown.body.filter)
    }

    // What somebody picks in the first menu is kept. A link into the log only shows its entry.
    @Test func thePickedKindIsKept() throws {
        UITestApp.prepare()
        var kept: [LogFilter.Level] = []
        let choice = EventLogChoice(level: .activity) { kept.append($0) }
        let body = EventLogPanel(choice: choice) {
            EventLogState(
                entries: [], names: [:], liveOn: true, metrics: CanvasMetrics(interfaceScale: 100))
        }
        expectEqual(body.filter, LogFilter(level: .activity))
        body.choose(LogFilter(level: .problems))
        #expect(kept.isEmpty)
        body.levelMenu.selectItem(withTitle: "Activity")
        body.levelMenu.sendAction(body.levelMenu.action, to: body.levelMenu.target)
        expectEqual(kept, [.activity])
    }

    // Two sessions with the same name are two choices.
    @Test func twoSessionsWithOneNameAreTwoChoices() async {
        let shown = await ShownEventLog(rows: [
            SessionRow.test(sessionId: "s1", name: "same"),
            SessionRow.test(sessionId: "s2", name: "same"),
        ])
        shown.model.append([event(1, "s1"), event(2, "s2")])
        await shown.settle()
        expectEqual(shown.menuTitles, ["Any session or PR", "", "same", "same"])
        shown.pick(shown.body.aboutMenu, 3)
        expectEqual(shown.rows.shown.map(\.sessionId), ["s2"])
    }

    // The menu keeps the choice, so it always shows what the table shows.
    @Test func aChoiceStaysInTheMenuAfterItsLastEntryLeavesTheLog() async {
        let rows = [SessionRow.test(sessionId: "s1", name: "alpha")]
        let shown = await ShownEventLog(rows: rows, max: 3)
        shown.model.append([event(1, "s1", .postToolUse), event(2, "s2", .postToolUse)])
        await shown.settle()
        shown.body.choose(LogFilter(level: .everything, about: .session("s1")))
        shown.append(
            (3...5).map { event($0, "s2", .postToolUse) },
            expected: (3...5).map {
                LogEntry(seq: $0, at: $0, sessionId: "s2", name: .postToolUse)
            })
        await shown.flush()
        expectEqual(shown.menuTitles, ["Any session or PR", "", "s2", "alpha"])
        expectEqual(shown.body.aboutMenu.selectedItem?.title, "alpha")
        #expect(shown.table.numberOfRows == 0 && !shown.body.emptyText.isHidden)
    }

    // A new session can change the place of each item. The open menu keeps its list, and AppKit
    // asks for the items before the next open, which gets the list of now.
    @Test func theMenuHoldsItsListWhileItIsOpen() async throws {
        let shown = await ShownEventLog(rows: [
            SessionRow.test(sessionId: "s1", name: "beta"),
            SessionRow.test(sessionId: "s2", name: "alpha"),
        ])
        shown.model.append([event(1, "s1")])
        await shown.settle()
        let menu = try #require(shown.body.aboutMenu.menu)
        shown.body.menuWillOpen(menu)
        shown.append(
            [event(2, "s2")],
            expected: [
                LogEntry(seq: 1, at: 1, sessionId: "s1", name: .stop),
                LogEntry(seq: 2, at: 2, sessionId: "s2", name: .stop),
            ])
        await shown.flush()
        expectEqual(shown.table.numberOfRows, 2)
        expectEqual(shown.menuTitles, ["Any session or PR", "", "beta"])
        // The choice of beta in the open menu, at its old place.
        shown.pick(shown.body.aboutMenu, 2)
        expectEqual(shown.body.filter.about, .session("s1"))
        shown.body.menuDidClose(menu)
        expectEqual(shown.menuTitles, ["Any session or PR", "", "beta"])
        shown.body.menuNeedsUpdate(menu)
        expectEqual(shown.menuTitles, ["Any session or PR", "", "alpha", "beta"])
        expectEqual(shown.body.aboutMenu.selectedItem?.title, "beta")
    }

    // MARK: - The rows

    @Test func aRowHasItsTimeItsMarkItsSessionAndItsText() async throws {
        let shown = await ShownEventLog(rows: [SessionRow.test(sessionId: "s1", name: "alpha")])
        let metrics = CanvasMetrics(interfaceScale: 100)
        let cell = EventLogCell(frame: NSRect(x: 0, y: 0, width: 600, height: 24))
        func show(_ entry: LogEntry) {
            cell.show(
                EventLogCellContent(entry, names: ["s1": "alpha"], now: entry.at), metrics: metrics)
            cell.layoutSubtreeIfNeeded()
        }
        show(LogEntry(seq: 1, at: 1000, sessionId: "s1", name: .postToolUse, tool: "Bash"))
        expectEqual(cell.time.stringValue, TimeText.clockMs(1000))
        #expect(cell.session.stringValue == "alpha" && !cell.session.isHidden)
        expectEqual(cell.text.stringValue, "PostToolUse (Bash)")
        #expect(cell.mark.isHidden && cell.count.isHidden)
        let sessionX = cell.session.frame.minX
        // With no session the text starts there.
        var log = EventLog()
        _ = log.record(approveFailed, at: 1)
        show(log.record(approveFailed, at: 2))
        #expect(cell.session.isHidden && cell.text.frame.minX == sessionX)
        #expect(!cell.mark.isHidden && cell.count.stringValue == "2×")
        expectEqual(cell.text.textColor, EventLogLook.line.nsColor)
        expectEqual(shown.table.rowHeight, 24)
        // Clicking never takes the keyboard.
        #expect(!shown.table.acceptsFirstResponder)
        shown.window.makeFirstResponder(shown.table)
        #expect(shown.window.firstResponder !== shown.table)
    }

    // The menu of a row copies what was clicked, also when a new entry has moved the rows since.
    @Test func theMenuOfARowCopiesIt() async throws {
        let shown = await ShownEventLog(rows: [SessionRow.test(sessionId: "s1", name: "alpha")])
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        shown.rows.pasteboard = pasteboard
        shown.model.append([event(1, "s1")])
        await shown.settle()
        let menu = try #require(shown.rows.menu(row: 0))
        expectEqual(menu.items.map(\.title), ["Copy this line", "Copy the details"])
        shown.append(
            [event(2, "s1", .preToolUse)],
            expected: [
                LogEntry(seq: 1, at: 1, sessionId: "s1", name: .stop),
                LogEntry(seq: 2, at: 2, sessionId: "s1", name: .preToolUse),
            ])
        await shown.flush()
        menu.performActionForItem(at: 0)
        expectEqual(pasteboard.string(forType: .string), "\(TimeText.clockMs(1))  alpha  Stop")
        menu.performActionForItem(at: 1)
        expectEqual(
            pasteboard.string(forType: .string)?.contains("From: Sessions and agents"), true)
        #expect(shown.rows.menu(row: -1) == nil && shown.rows.menu(row: 9) == nil)
    }

    // MARK: - An open row

    // The open row is higher by its details, and its buttons lead where the record says.
    @Test func anOpenRowShowsItsDetailsAndItsButtons() async throws {
        let shown = await ShownEventLog(level: .problems)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        shown.rows.pasteboard = pasteboard
        var went: [String] = []
        shown.body.links = EventLogLinks(
            canOpen: { $0 == .pr("a/b#7") }, open: { went.append("\($0)") },
            openSetting: { went.append($0) })
        shown.model.record(approveFailed)
        await shown.settle()
        shown.rows.open(try #require(shown.rows.entry(atRow: 0)?.id))
        shown.body.layoutSubtreeIfNeeded()
        #expect(shown.table.rect(ofRow: 0).height > 60)
        #expect(shown.rows.detail.superview === shown.cell(0))
        let buttons = shown.rows.detail.buttons
        expectEqual(
            shown.rows.detail.actions.map(\.title),
            ["Go to a/b#7", "Open in Settings", "Show around this time", "Copy"])
        buttons[0].performClick(nil)
        buttons[1].performClick(nil)
        buttons[3].performClick(nil)
        expectEqual(went, ["\(LogSubject.pr("a/b#7"))", "github"])
        expectEqual(pasteboard.string(forType: .string)?.contains("It said: gh: 422"), true)
        shown.rows.open(nil)
        expectEqual(shown.table.rect(ofRow: 0).height, 24)
    }

    // The row somebody reads stays where it is while new ones come in above it, also when it
    // happens again. At the top with nothing open, the new ones show.
    @Test func yourPlaceStaysWhileNewEntriesArrive() async throws {
        let shown = await ShownEventLog()
        shown.model.append((1...200).map { event($0, "s1") })
        await shown.settle()
        func more(_ last: Int) async {
            await shown.clock.waitForSleepers(1)
            shown.clock.advance(by: EventBatcher.gap)
            await waitUntil { shown.rows.entry(atRow: 0)?.seq == last }
            await shown.settle()
        }
        shown.model.append([event(201, "s1")])
        await more(201)
        expectEqual(shown.top, 0)
        let clip = shown.rows.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 905))
        let seen = try #require(shown.rows.entry(atRow: shown.table.row(at: NSPoint(x: 5, y: 906))))
        shown.model.append((202...230).map { event($0, "s1") })
        await more(230)
        expectEqual(Double(shown.top), 905 + 29 * 24)
        let row = shown.table.row(at: NSPoint(x: 5, y: shown.top + 1))
        expectEqual(shown.rows.entry(atRow: row)?.seq, seen.seq)
        // An open row stays too, with its details.
        clip.scroll(to: .zero)
        shown.rows.open(230)
        let before = shown.table.rect(ofRow: 0).minY - shown.top
        shown.model.append([event(231, "s1"), event(232, "s1")])
        await more(232)
        expectEqual(shown.rows.openRow, 2)
        expectEqual(shown.table.rect(ofRow: 2).minY - shown.top, before)
    }

    @Test func aroundThisTimeShowsWhatCameBeforeAndAfter() async throws {
        let shown = await ShownEventLog(level: .problems)
        shown.model.append((1...100).map { event($0, "s1") })
        shown.model.record(approveFailed)
        shown.model.append((101...200).map { event($0, "s1") })
        await shown.clock.waitForSleepers(1)
        shown.clock.advance(by: EventBatcher.gap)
        await waitUntil { shown.table.numberOfRows == 1 }
        await shown.settle()
        shown.rows.open(101)
        try #require(shown.rows.detail.buttons.dropLast().last).performClick(nil)
        expectEqual(shown.body.filter, LogFilter(level: .everything))
        expectEqual(shown.table.numberOfRows, 201)
        expectEqual(shown.rows.openRow, 100)
        let sight = shown.rows.scrollView.contentView.bounds
        #expect(abs(shown.table.rect(ofRow: 100).midY - sight.midY) < 2)
    }

    // MARK: - A small panel

    // At its smallest the rows need the room: the search and the count wait until it's higher, the
    // time is in the details, and a menu that leaves nothing out says so in one word.
    @Test func aSmallPanelGivesItsRoomToTheRows() async throws {
        let shown = await ShownEventLog(rows: [SessionRow.test(sessionId: "s1", name: "alpha")])
        shown.model.append([event(1, "s1")])
        await shown.settle()
        let wide = shown.body.sourceMenu.frame.width
        let before = try #require(shown.cell(0))
        #expect(!before.time.isHidden)
        shown.body.frame.size = NSSize(width: 200, height: 92)
        shown.body.layoutSubtreeIfNeeded()
        let cell = try #require(shown.cell(0))
        cell.layoutSubtreeIfNeeded()
        #expect(cell.time.isHidden && cell.text.frame.maxX <= 200)
        #expect(shown.body.search.isHidden && shown.body.countLabel.isHidden)
        #expect(shown.body.sourceMenu.frame.width < wide / 2)
        #expect(shown.body.aboutMenu.frame.maxX <= shown.body.more.frame.minX)
        #expect(shown.rows.frame.height >= 2 * 24)
        // A search that leaves something out always shows.
        shown.body.choose(LogFilter(level: .everything, search: "Stop"))
        shown.body.layoutSubtreeIfNeeded()
        #expect(!shown.body.search.isHidden)
    }

    // The menu opens the search that a small panel hides, and it goes again when you leave it
    // empty.
    @Test func theMenuOpensAHiddenSearch() async throws {
        let shown = await ShownEventLog()
        expectEqual(shown.body.moreMenu().items.map(\.title), ["Clear the Event log…"])
        shown.body.frame.size = NSSize(width: 200, height: 92)
        shown.body.layoutSubtreeIfNeeded()
        let menu = shown.body.moreMenu()
        expectEqual(menu.items.map(\.title), ["Search", "", "Clear the Event log…"])
        menu.performActionForItem(at: 0)
        shown.body.layoutSubtreeIfNeeded()
        #expect(!shown.body.search.isHidden && shown.body.search.currentEditor() != nil)
        shown.window.makeFirstResponder(nil)
        shown.body.layoutSubtreeIfNeeded()
        #expect(shown.body.search.isHidden)
    }

    // The details say the first line again only when the row cuts it.
    @Test func theDetailsRepeatOnlyWhatTheRowCuts() async throws {
        let shown = await ShownEventLog(level: .problems)
        shown.model.record(approveFailed)
        await shown.settle()
        shown.rows.open(try #require(shown.rows.entry(atRow: 0)?.id))
        shown.body.layoutSubtreeIfNeeded()
        let first = try #require(
            shown.rows.detail.subviews.compactMap { $0 as? NSTextField }
                .first { $0.stringValue == approveFailed.text })
        #expect(first.isHidden)
        shown.body.frame.size.width = 200
        shown.body.layoutSubtreeIfNeeded()
        shown.rows.detail.layoutSubtreeIfNeeded()
        #expect(!first.isHidden)
    }

    // What you type starts behind the magnifier, not on top of it.
    @Test func theSearchKeepsItsMagnifier() async throws {
        let shown = await ShownEventLog()
        shown.window.makeFirstResponder(shown.body.search)
        let editor = try #require(shown.body.search.currentEditor()?.superview)
        let cell = try #require(shown.body.search.cell as? NSSearchFieldCell)
        let words = cell.searchTextRect(forBounds: shown.body.search.bounds)
        // The editor starts a little before the words, as it has a space of its own.
        #expect(abs(editor.frame.minX - words.minX) < 4 && editor.frame.minX > 16)
    }

    // MARK: - Links into the log

    @Test func aLinkOpensItsEntryAndSaysWhenItHasGone() async throws {
        let shown = await ShownEventLog()
        shown.body.choose(LogFilter(level: .errors, source: .modules, search: "x"))
        shown.model.record(refreshFailed)
        shown.model.record(approveFailed)
        // The entry comes with the next batch.
        shown.model.show(.pr("a/b#7"))
        await shown.clock.waitForSleepers(1)
        shown.clock.advance(by: EventBatcher.gap)
        await waitUntil { shown.rows.openRow != nil }
        expectEqual(shown.body.filter, LogFilter())
        #expect(shown.body.search.stringValue.isEmpty)
        expectEqual(shown.rows.openRow.flatMap(shown.rows.entry(atRow:))?.record, approveFailed)
        #expect(shown.model.asked == nil && shown.body.goneText.isHidden)
        shown.model.show(.module("gone"))
        await waitUntil { !shown.body.goneText.isHidden }
        expectEqual(
            shown.body.goneText.stringValue,
            "Details no longer available.")
        #expect(shown.model.asked == nil)
        // The next link that finds its row takes the line away, though the filter stays the same.
        shown.model.show(.pr("a/b#7"))
        await waitUntil { shown.body.goneText.isHidden }
        #expect(shown.rows.openRow != nil && shown.body.filter == LogFilter())
    }

    // A session with nothing wrong isn't empty, so the panel offers what it did.
    @Test func aPickedSessionWithNothingWrongOffersEverything() async throws {
        let shown = await ShownEventLog(level: .problems)
        shown.model.append([event(1, "s1")])
        await waitUntil { shown.model.entries.count == 1 }
        await shown.settle()
        #expect(shown.body.hintButton.isHidden)
        shown.body.choose(LogFilter(about: .session("s1")))
        expectEqual(shown.body.emptyText.stringValue, EventLogPanel.noProblems)
        #expect(!shown.body.hintButton.isHidden)
        expectEqual(shown.body.hintButton.title, "Show everything")
        shown.body.hintButton.performClick(nil)
        expectEqual(shown.body.filter, LogFilter(level: .everything, about: .session("s1")))
        #expect(shown.table.numberOfRows == 1 && shown.body.hintButton.isHidden)
    }
}
