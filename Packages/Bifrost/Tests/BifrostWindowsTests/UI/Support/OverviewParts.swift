import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The wall time of a test: the ages read it, and a test moves it with the manual clock.
@MainActor
final class TestWallClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)

    var milliseconds: Int { date.millisecondsSince1970 }

    func advance(_ seconds: Double) { date += seconds }
}

// What the parts record: the row IDs of the open action, of the hold command and of the row
// menu. It also holds the key filter of the window, which the window makes after the parts.
@MainActor
final class OverviewSinks {
    var opened: [String] = []
    var holdOpened: [String] = []
    var menus: [(id: String, point: NSPoint, view: NSView)] = []
    var filter: WindowKeyFilter?
}

// One Overview body in a window that is never ordered front: the model with a store in a test
// folder, a session list with the rows of the test, the layout with overview:1, and the key
// filter of the app on the window. The Interface scale is 100, so one layout unit is one point.
// A row is found by its name, as somebody finds it.
@MainActor
final class OverviewParts {
    static let panelID = panel("overview:1")
    nonisolated static let narrow = NSSize(width: 370, height: 600)
    nonisolated static let wide = NSSize(width: 880, height: 600)

    let folder: TemporaryFolder
    let source = FakeRowSource()
    let sessions: SessionListModel
    let selection: SelectionModel
    let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
    let store: UIStateStore
    let clock = ManualClock()
    let wall = TestWallClock()
    let model: OverviewModel
    let look = PanelLook()
    let panels: OverviewPanels
    let window: RecordingWindow
    let content: KeyRecordingView
    let body: OverviewPanel
    let commands: KeyCommands
    let filter: WindowKeyFilter
    let sinks = OverviewSinks()

    // prepare changes the model before anything shows, so nothing of it comes in with a movement.
    init(
        rows: [SessionRow], size: NSSize = OverviewParts.narrow,
        prepare: (OverviewModel) -> Void = { _ in }
    ) async throws {
        UITestApp.prepare()
        folder = try TemporaryFolder()
        store = await UIStateStore.open(
            file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        sessions = SessionListModel.reading(source)
        selection = SelectionModel(list: sessions)
        window = RecordingWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.actsAsKey = true
        window.appearance = NSAppearance(named: .darkAqua)
        content = KeyRecordingView(frame: NSRect(origin: .zero, size: size))
        window.contentView = content
        let (wall, sinks) = (wall, sinks)
        model = OverviewModel(
            store: store, sessions: sessions, selection: selection, layout: layout, clock: clock,
            now: { wall.date })
        panels = OverviewPanels(model: model, look: look, filter: { sinks.filter })
        body = try #require(panels.body(for: Self.panelID) as? OverviewPanel)
        commands = KeyCommands(
            layout: layout, sideBar: SideBarModel(layout: layout, store: store),
            selection: selection, overviews: panels, openChat: { sinks.holdOpened.append($0) },
            menu: { _ in })
        filter = WindowKeyFilter(
            window: window, commands: commands, selection: selection,
            keys: KeyMap([.dictation: .off]))
        sinks.filter = filter
        model.open = { sinks.opened.append($0) }
        model.showRowMenu = { row, point, view in sinks.menus.append((row.name, point, view)) }
        prepare(model)
        source.apply(rows: rows, error: nil)
        layout.apply(.open(Self.panelID))
        body.frame = content.bounds
        body.autoresizingMask = [.width, .height]
        content.addSubview(body)
        await settle()
    }

    deinit { folder.remove() }

    var list: OverviewListView { body.list }
    var config: OverviewConfig { model.config(Self.panelID) }
    var now: Int { wall.milliseconds }

    func apply(_ rows: [SessionRow]) async {
        source.apply(rows: rows, error: nil)
        await settle()
    }

    // Wait until the tiles have the values of the model now.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil(sourceLocation: sourceLocation) { [self] in
            list.input == OverviewInput(model: model, panel: Self.panelID, look: look)
        }
        body.layoutSubtreeIfNeeded()
    }

    // MARK: - What it shows

    var shown: [String] { list.shown }

    // The name of the selected row.
    var selected: String? { model.selectedSpot.flatMap(model.line)?.name }

    func line(_ name: String) -> OverviewLine? {
        list.tilesScene.lines.values.first { $0.name == name }
    }

    // Where a row or a heading is in the tiles, or nil when it isn't there or scrolled away.
    func frame(_ name: String) -> NSRect? { list.frame(name) }

    // MARK: - The pointer and the keys

    func mouse(
        _ type: NSEvent.EventType, _ name: String, clicks: Int = 1,
        flags: NSEvent.ModifierFlags = [], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        list.mouse(type, name, clicks: clicks, flags: flags, sourceLocation: sourceLocation)
    }

    func click(_ name: String) { list.click(name) }

    // So long after a click that it can't become a double-click any more.
    func endClick() async {
        clock.advance(by: OverviewListView.secondClickTime)
        await waitUntil { [self] in !list.isClicking }
    }

    func doubleClick(_ name: String) { list.doubleClick(name) }

    // The pointer moves over the middle of the row, or leaves the tiles (nil).
    func hover(_ name: String?) {
        if let name { mouse(.mouseMoved, name) } else { list.hover(at: nil) }
    }

    func send(_ id: String, _ mods: Set<USKeyboard.Mod> = [], down: Bool = true) {
        guard
            let event = USKeyboard.keyEvent(
                down: down, id: id, mods: mods, isRepeat: false, window: window)
        else { return }
        window.sendEvent(event)
    }
}

extension OverviewListView {
    // Tile by tile, from top to bottom: "# Idle" for a heading, the name of a row, and "3 more".
    var shown: [String] {
        tilesScene.layout.tiles.flatMap { tile in
            ["# \(tile.kind.title)"]
                + tilesScene.layout.rows.filter { $0.kind == tile.kind }.map(name)
        }
    }

    func frame(_ name: String) -> NSRect? {
        layoutSubtreeIfNeeded()
        let layout = tilesScene.layout
        if let tile = layout.tiles.first(where: { $0.kind.title == name }) {
            var rect = tile.rect
            rect.h = min(rect.h, 30)
            return tilesScene.metrics.points(rect)
        }
        guard let row = layout.rows.first(where: { self.name($0) == name }) else { return nil }
        var rect = row.rect
        if layout.scroll != nil { rect.y -= tilesScene.offset }
        let frame = tilesScene.metrics.points(rect)
        return frame.intersects(bounds) ? frame : nil
    }

    // On the middle of a row or a heading.
    func mouse(
        _ type: NSEvent.EventType, _ name: String, clicks: Int = 1,
        flags: NSEvent.ModifierFlags = [], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard let frame = frame(name) else {
            Issue.record("There's no \(name) in \(shown).", sourceLocation: sourceLocation)
            return
        }
        mouse(type, at: NSPoint(x: frame.midX, y: frame.midY), clicks: clicks, flags: flags)
    }

    func mouse(
        _ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1,
        flags: NSEvent.ModifierFlags = []
    ) {
        guard
            let event = NSEvent.mouseEvent(
                with: type, location: convert(point, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 0)
        else { return }
        switch type {
        case .leftMouseDown: mouseDown(with: event)
        case .leftMouseUp: mouseUp(with: event)
        case .rightMouseDown: rightMouseDown(with: event)
        default: mouseMoved(with: event)
        }
    }

    func click(_ name: String, clicks: Int = 1) {
        mouse(.leftMouseDown, name, clicks: clicks)
        mouse(.leftMouseUp, name, clicks: clicks)
    }

    func doubleClick(_ name: String) {
        click(name)
        click(name, clicks: 2)
    }

    private func name(_ row: TileLayout.Row) -> String {
        switch row.content {
        case .spot(let spot): tilesScene.lines[spot]?.name ?? ""
        case .more(let count): "\(count) more"
        }
    }
}

// A session for the tests: an idle one of Bifrost with the name and the time of the test.
func overviewRow(
    _ number: Int, name: String? = nil, state: SessionState = .idle, kind: SessionKind = .owned,
    cwd: String = "/work/demo/app", lastActivity: Int = 1
) -> SessionRow {
    let id = String(format: "5a0e%04d-0000-4000-8000-000000000000", number)
    return SessionRow.test(
        sessionId: id, name: name ?? "session \(number)", kind: kind, cwd: cwd, state: state,
        lastActivity: lastActivity)
}

// What a session does, with the state and the alert that go with it.
func overviewRow(
    _ number: Int, _ name: String, _ activity: SessionActivity, cwd: String = "/work/demo/app"
) -> SessionRow {
    let since = activity.since ?? 1
    var row = overviewRow(number, name: name, cwd: cwd, lastActivity: since)
    row.activity = activity
    switch activity.state {
    case .question, .approval: (row.state, row.alert) = (.needsYou, .red(.prompt, since: since))
    case .error: (row.state, row.alert) = (.error, .red(.error, since: since))
    case .finished: (row.state, row.alert) = (.needsYou, .yellow(since: since))
    case .working, .waitingForAgents: row.state = .working
    case .parked: row.state = .parked
    case .interrupted, nil: break
    }
    return row
}
