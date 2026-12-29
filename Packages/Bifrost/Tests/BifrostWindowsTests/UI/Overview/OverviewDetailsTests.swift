// The details of an Overview (docs/behaviour/overview.md, "Details") and the agents of a session in
// them, on made-up rows. The windows are never ordered front.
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
final class DetailsParts {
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
        // A question with choices and an approval are a prompt for the session list too, and aren't
        // answered here.
        let entries = rows.map { row in
            if row.state == .parked { return Entry.stopped(row.sessionId) }
            let asks =
                switch row.activity.request {
                case .questions(let asked): asked.contains { !$0.choices.isEmpty }
                case .approval, .several: true
                case nil: false
                }
            var entry = Entry.running(
                row.sessionId, status: asks ? .waiting : .idle,
                waitingFor: asks ? "permission prompt" : nil)
            // One in ordinary words, which is answered here.
            if row.activity.state == .question, !asks { entry.jobState = .blocked }
            return entry
        }
        h = try await ActionsHarness(
            active: zip(rows, entries).filter { $0.0.state != .parked }.map(\.1), all: entries)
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
    // Closed at first. The key opens them beside the tiles and closes them again, and the rows get
    // their width back.
    @Test func theKeyOpensAndClosesThem() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        #expect(p.pane == nil)
        expectEqual(p.overviews.model.shownKey(.toggleDetails), "⇧I")
        let width = p.overview.list.frame.width
        await p.toggle()
        let pane = try #require(p.pane)
        expectEqual(pane.frame.width, DetailsSplit.width)
        expectEqual(p.overview.list.frame.width, width - DetailsSplit.width)
        expectEqual(pane.frame.height, p.overview.list.frame.height)
        await p.toggle()
        #expect(p.pane == nil)
        expectEqual(p.overview.list.frame.width, width)
    }

    @Test func inANarrowPanelTheyGoUnderTheRows() async throws {
        let p = try await DetailsParts([stock()], size: NSSize(width: 520, height: 600))
        defer { p.close() }
        await p.toggle()
        let pane = try #require(p.pane)
        expectEqual(pane.frame.width, p.overview.list.frame.width)
        let rows = p.overview.list.convert(p.overview.list.bounds, to: nil)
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
        #expect(p.window.firstResponder === p.overview.list)
        p.h.runner.run(.sendMessage, s1)
        #expect(p.h.layout.layout.frame(of: .selectedItem) != nil)
    }

    // The menu of a body goes to the send box in it, also while an Overview shows its details.
    @Test func sendMessageGoesToTheBoxOfItsOwnMenu() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        let driver = MenuDriver()
        defer { driver.menu.close() }
        p.overviews.model.menu = driver.menu
        await p.toggle()
        let panel = try #require(p.part.body(for: .selectedItem) as? SelectedItemPanel)
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        p.overview.addSubview(panel)
        panel.layoutSubtreeIfNeeded()
        for body in [panel, try #require(p.pane)] {
            p.model.more(s1, from: body.host)
            let send = try #require(
                driver.root.list.state.rows.firstIndex { $0.spec?.label == "Send message..." })
            try driver.click(driver.row(send))
            #expect(body.sendBox.hasFocus)
        }
        panel.removeFromSuperview()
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
        expectEqual(model.problem?.text, "Resumed 1 session.\n\(error)")
        await p.toggle()
        #expect(model.problem == nil)
    }

    // MARK: - The list

    // The key of the rows goes into the list of the details. The arrows move through it, Esc goes
    // back to the rows, and so does the key again.
    @Test func theKeyboardGoesIntoTheListAndBack() async throws {
        let p = try await DetailsParts([stock()])
        defer { p.close() }
        await p.toggle()
        let pane = try #require(p.pane)
        await waitUntil {
            pane.layoutSubtreeIfNeeded()
            return !pane.reader.shown.isEmpty
        }
        p.overviews.model.showAgents(s1)
        #expect(p.window.firstResponder === pane.list)
        func press(_ id: String) throws {
            let event = try #require(
                USKeyboard.keyEvent(
                    down: true, id: id, mods: [], isRepeat: false, window: p.window))
            pane.list.keyDown(with: event)
        }
        try press("ArrowDown")
        expectEqual(p.model.picked(in: s1), .agent("north"))
        try press("Enter")
        guard case .details(let details) = p.model.content else { throw HarnessError.noDialog }
        expectEqual(details.activity.lines.filter(\.isOpen).map(\.id), [.agent("north")])
        try press("Escape")
        #expect(p.window.firstResponder === p.overview.list)
        p.overviews.model.showAgents(s1)
        #expect(p.window.firstResponder === pane.list)
        p.overviews.model.showAgents(s1)
        #expect(p.window.firstResponder === p.overview.list)
        #expect(p.h.layout.layout.frame(of: .selectedItem) == nil)
    }

    // The icons of the lines in sight turn, and nothing else does.
    @Test func onlyWhatShowsTurns() async throws {
        var row = stock()
        row.activity.agents = many(15)
        let p = try await DetailsParts([row], size: NSSize(width: 1100, height: 420))
        defer { p.close() }
        await p.toggle()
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
            p.overviews.model.pulls = PullsWaiting(toReview: ["a", "b"], failedChecks: ["c"])
            await p.toggle()
            p.overview.list.focus()
            try await Task.sleep(for: .milliseconds(300))
            try save(p.overview, name)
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
            Snapshot.image(of: view, background: ThemeTokens.panelFocus(transparency: 0).nsColor))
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
