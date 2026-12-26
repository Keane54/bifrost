// The details of an Overview (docs/behaviour/overview.md, "Details") and the agents of a session in
// them, on a list of made-up rows. The windows are never ordered front.
import AppKit
import BifrostChatTestSupport
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// An Overview and Selected Item with one runner, as the app has them.
@MainActor
private final class DetailsParts {
    nonisolated static let now = 1_800_000_000_000

    let h: ActionsHarness
    let source = FakeRowSource()
    let overviews: OverviewPanels
    let part: SelectedItemPanels
    let window: SnapshotBifrostWindow
    let overview: OverviewPanel
    let commands: KeyCommands
    private let panel = PanelID.overview(1)

    init(_ rows: [SessionRow], size: NSSize = NSSize(width: 1100, height: 560)) async throws {
        h = try await ActionsHarness(active: rows.map { Entry.running($0.sessionId) })
        h.list.read(from: source)
        source.apply(rows: rows, error: nil)
        let model = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock,
            now: { Date(timeIntervalSince1970: Double(DetailsParts.now) / 1000) })
        overviews = OverviewPanels(model: model, look: h.look, filter: { nil })
        part = SelectedItemPanels(runner: h.runner, overviews: model, look: h.look)
        let layout = h.layout
        layout.apply(.open(.overview(1)))
        commands = KeyCommands(
            layout: layout, sideBar: SideBarModel(layout: layout, store: h.store),
            selection: h.selection, overviews: overviews, openChat: { layout.openChat($0) },
            menu: { _ in })
        window = SeenSnapshotWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        overview = try #require(overviews.body(for: .overview(1)) as? OverviewPanel)
        window.contentView = overview
        overview.frame = NSRect(origin: .zero, size: size)
        h.selection.selectedId = rows.first?.sessionId
        overview.layoutSubtreeIfNeeded()
    }

    var model: SelectedItemModel { part.model }
    var isOpen: Bool { overviews.model.config(panel).showsDetails }
    var pane: SelectedItemPanel? { overview.details.details }

    func toggle() async {
        commands.run(.toggleDetails)
        let isOpen = isOpen
        await waitUntil {
            self.overview.layoutSubtreeIfNeeded()
            return (self.pane != nil) == isOpen
        }
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

private func session(
    _ id: String, _ name: String, _ state: SessionState = .working, _ activity: SessionActivity
) -> SessionRow {
    var row = SessionRow.test(
        sessionId: id, name: name, cwd: "/work/demo/shop", state: state)
    row.branch = "feat/stock-count"
    row.activity = activity
    row.startedAt = DetailsParts.now - 3_600_000
    row.usage = LiveUsage(model: "claude-opus-4-1", contextPercent: 41, costUsd: 3.2)
    return row
}

private func stock() -> SessionRow {
    session(s1, "stock-count", .working, .testAgents(now: DetailsParts.now))
}

@Suite("the details of an Overview", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewDetailsTests {
    // Closed at first. The key opens them beside the rows and closes them again, and the rows get
    // their width back.
    @Test func theKeyOpensAndClosesThem() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        #expect(p.pane == nil)
        expectEqual(p.overviews.model.shownKey(.toggleDetails), "⇧I")
        let width = p.overview.rows.frame.width
        await p.toggle()
        let pane = try #require(p.pane)
        expectEqual(pane.frame.width, DetailsSplit.width)
        expectEqual(p.overview.rows.frame.width, width - DetailsSplit.width)
        expectEqual(pane.frame.height, p.overview.rows.frame.height)
        await p.toggle()
        #expect(p.pane == nil)
        expectEqual(p.overview.rows.frame.width, width)
    }

    @Test func inANarrowPanelTheyGoUnderTheRows() async throws {
        let p = try await DetailsParts([stock()], size: NSSize(width: 520, height: 600))
        defer { p.close() }
        await p.toggle()
        let pane = try #require(p.pane)
        expectEqual(pane.frame.width, p.overview.rows.frame.width)
        let rows = p.overview.rows.convert(p.overview.rows.bounds, to: nil)
        let details = pane.convert(pane.bounds, to: nil)
        #expect(rows.minY >= details.maxY)
        #expect(rows.height > details.height)
    }

    // Send message goes to the box of the details while they show, and opens no other panel.
    @Test func sendMessageGoesToTheDetails() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        await p.toggle()
        p.h.runner.run(.sendMessage, s1)
        expectEqual(p.pane?.sendBox.hasFocus, true)
        #expect(p.h.layout.layout.frame(of: .selectedItem) == nil)
        // Closing them never leaves the keyboard in a box that's gone.
        await p.toggle()
        #expect(p.window.firstResponder === p.overview.rows)
        p.h.runner.run(.sendMessage, s1)
        #expect(p.h.layout.layout.frame(of: .selectedItem) != nil)
    }

    // The button of the panel goes to the panel's own box, also while an Overview shows its
    // details.
    @Test func sendMessageInThePanelStaysInThePanel() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        await p.toggle()
        let panel = try #require(p.part.body(for: .selectedItem) as? SelectedItemPanel)
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        p.overview.addSubview(panel)
        panel.layoutSubtreeIfNeeded()
        guard case .details(let details) = p.model.content else {
            Issue.record("No session shows.")
            return
        }
        let button = try #require(details.buttons.first { $0.action == .sendMessage })
        p.model.press(button, sessionId: s1, anchor: panel.host)
        #expect(panel.sendBox.hasFocus)
        p.model.press(button, sessionId: s1, anchor: p.pane?.host)
        expectEqual(p.pane?.sendBox.hasFocus, true)
        panel.removeFromSuperview()
    }

    // The session is in a terminal of its own, so that's where Enter goes.
    @Test func enterOnAnAgentOpensTheTerminalOfItsSession() async throws {
        var row = stock()
        row.kind = .external
        let p = try await DetailsParts([row])
        defer { p.close() }
        var opened: [String] = []
        p.overviews.model.openTerminal = { opened.append($0) }
        p.model.toggleAgents(s1)
        p.model.enterAgent()
        expectEqual(opened, [s1])
    }

    // An error and a notice are in one place: in the details while they show, and otherwise under
    // the rows.
    @Test func anErrorAndANoticeShowOnce() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        let messages = p.h.runner.messages
        messages.sendFailed(messages.sendStarts(s1), .noMessages)
        messages.notify("Resumed 1 session.")
        let error = try #require(messages.error)
        let model = p.overviews.model
        model.actionError = { messages.error }
        model.actionNotice = { messages.notice }
        func line() -> String? {
            OverviewPanelState(model: model, panel: .overview(1), look: p.h.look).error
        }
        expectEqual(line(), "Resumed 1 session.\n\(error)")
        await p.toggle()
        #expect(line() == nil)
    }

    // MARK: - The agents

    // The key of the list shows the agents and gives them the keyboard. The arrows move through
    // them, Esc goes back to the rows, and the key again hides them.
    @Test func theKeyboardGoesIntoTheAgentsAndBack() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        await p.toggle()
        let pane = try #require(p.pane)
        p.overviews.model.showAgents(s1)
        #expect(p.model.showsAgents(s1))
        #expect(p.window.firstResponder === pane.agents)
        func press(_ id: String) throws {
            let event = try #require(
                USKeyboard.keyEvent(
                    down: true, id: id, mods: [], isRepeat: false, window: p.window))
            pane.agents.keyDown(with: event)
        }
        func agents() throws -> AgentsSection {
            guard case .details(let details) = p.model.content, let agents = details.agents
            else { throw HarnessError.noDialog }
            return agents
        }
        try expectEqual(agents().picked, "agent:outlet")
        try press("ArrowDown")
        try expectEqual(agents().picked, "agent:north")
        for _ in 0..<3 { try press("ArrowDown") }
        try press("Enter")
        try expectEqual(agents().lines.last?.id, "agent:shop")
        try press("Escape")
        #expect(p.window.firstResponder === p.overview.rows)
        p.overviews.model.showAgents(s1)
        #expect(!p.model.showsAgents(s1))
        #expect(p.h.layout.layout.frame(of: .selectedItem) == nil)
    }

    // Hide agents is still in sight at the end of a long list.
    @Test func hideAgentsStaysInSight() async throws {
        var row = stock()
        row.activity.agents = many(15)
        let p = try await DetailsParts([row], size: NSSize(width: 1100, height: 420))
        defer { p.close() }
        await p.toggle()
        p.model.toggleAgents(s1)
        let pane = try #require(p.pane)
        let scroll = try #require(firstScroll(in: pane))
        await waitUntil {
            pane.layoutSubtreeIfNeeded()
            return (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height * 2
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 330))
        scroll.reflectScrolledClipView(scroll.contentView)
        pane.layoutSubtreeIfNeeded()
        // The table beside it fills a moment after it opens.
        try await Task.sleep(for: .milliseconds(300))
        try save(p.overview, "details-scrolled")
        // The icons of the lines in sight turn, and nothing else does.
        let clip = scroll.contentView
        func signs() -> [(turns: Bool, frame: NSRect, shows: Bool)] {
            all(TurningSignView.self, in: pane).map { sign in
                let frame = clip.convert(sign.bounds, from: sign)
                return (sign.isTurning, frame, frame.intersects(clip.bounds))
            }
        }
        for _ in 0..<50 where !signs().allSatisfy({ $0.turns == $0.shows }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            signs().allSatisfy { $0.turns == $0.shows }, "\(signs()) in \(clip.bounds)")
        #expect(signs().contains { $0.turns })
        #expect(signs().count { $0.turns } < 10)
    }

    // MARK: - The pictures

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let now = DetailsParts.now
        let rows = [
            stock(), session(s2, "ledger-fix", .needsYou, .testApproval(now: now)),
            session(s3, "voucher-totals", .needsYou, .testQuestion(now: now)),
        ]
        for (name, size) in [
            ("details-wide", NSSize(width: 1100, height: 620)),
            ("details-narrow", NSSize(width: 560, height: 900)),
        ] {
            let p = try await DetailsParts(rows, size: size)
            defer { p.close() }
            await p.toggle()
            p.model.toggleAgents(s1)
            try await Task.sleep(for: .milliseconds(300))
            try save(p.overview, name)
        }
        // Everything at once, as somebody finds it in the morning.
        for (name, size) in [
            ("overview-820", NSSize(width: 820, height: 1000)),
            ("overview-1100", NSSize(width: 1100, height: 800)),
        ] {
            let p = try await DetailsParts(rows, size: size)
            defer { p.close() }
            p.source.recent = .test(now: now)
            p.overviews.model.pulls = PullsWaiting(toReview: 2, failedChecks: 1)
            await p.toggle()
            p.overview.rows.focus()
            try await Task.sleep(for: .milliseconds(300))
            try save(p.overview, name)
        }
        for (name, id, size) in [
            ("selected-item-agents", s1, NSSize(width: 680, height: 760)),
            ("selected-item-approval", s2, NSSize(width: 420, height: 620)),
            ("selected-item-question", s3, NSSize(width: 420, height: 720)),
        ] {
            let p = try await DetailsParts(rows, size: size)
            defer { p.close() }
            p.h.selection.selectedId = id
            if id == s1 { p.model.toggleAgents(s1) }
            let body = try #require(p.part.body(for: .selectedItem))
            p.window.contentView = body
            body.frame = NSRect(origin: .zero, size: size)
            body.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            try save(body, name)
        }
    }

    private func many(_ count: Int) -> [SessionAgent] {
        (1...count).map { number in
            SessionAgent(
                id: "a\(number)", task: "Stock of shelf \(number)", type: "general-purpose",
                tool: ToolRun("reading shelf.csv", since: DetailsParts.now - 60_000),
                lastActivityAt: DetailsParts.now - 60_000,
                startedAt: DetailsParts.now - number * 60_000)
        }
    }

    private func save(_ view: NSView, _ name: String) throws {
        guard ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1" else { return }
        view.layoutSubtreeIfNeeded()
        let image = try #require(
            Snapshot.image(of: view, background: ThemeTokens.panel(transparency: 0).nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    private func firstScroll(in view: NSView) -> NSScrollView? {
        all(NSScrollView.self, in: view).first { $0.documentView is NSTextView == false }
    }

    private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        view.subviews.flatMap { [$0 as? Kind].compactMap(\.self) + all(kind, in: $0) }
    }
}

// The turning icon runs in macOS and not in Bifrost, and only while somebody can see it.
@Suite("the turning sign", .testTimeLimit, .tags(.window))
@MainActor
struct TurningSignTests {
    @Test func itTurnsOnlyInAWindowThatShows() {
        UITestApp.prepare()
        let window = SeenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let sign = TurningSignView()
        sign.frame = NSRect(x: 0, y: 0, width: 14, height: 14)
        sign.show(size: 14, colour: Look.text, isStill: false)
        #expect(!sign.isTurning)
        window.contentView?.addSubview(sign)
        #expect(sign.isTurning)
        sign.isHidden = true
        #expect(!sign.isTurning)
        sign.isHidden = false
        #expect(sign.isTurning)
        window.isSeen = false
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!sign.isTurning)
        window.isSeen = true
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(sign.isTurning)
        sign.show(size: 14, colour: Look.text, isStill: true)
        #expect(!sign.isTurning)
        sign.show(size: 14, colour: Look.text, isStill: false)
        sign.removeFromSuperview()
        #expect(!sign.isTurning)
    }

    @Test func itStopsWhenItScrollsAway() throws {
        UITestApp.prepare()
        let window = SeenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let long = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 1000))
        scroll.documentView = long
        window.contentView = scroll
        let sign = TurningSignView()
        sign.frame = NSRect(x: 0, y: 0, width: 14, height: 14)
        sign.show(size: 14, colour: Look.text, isStill: false)
        long.addSubview(sign)
        scroll.contentView.scroll(to: .zero)
        #expect(sign.isTurning)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        #expect(!sign.isTurning)
        scroll.contentView.scroll(to: .zero)
        #expect(sign.isTurning)
    }
}

// Windows that say they're in view without ever being on the screen.
private final class SeenSnapshotWindow: SnapshotBifrostWindow {
    override var occlusionState: NSWindow.OcclusionState { .visible }
}

private final class SeenWindow: NSWindow {
    var isSeen = true
    override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
}
