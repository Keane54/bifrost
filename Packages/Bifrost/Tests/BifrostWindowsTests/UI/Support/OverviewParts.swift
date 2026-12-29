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

    init(rows: [SessionRow], size: NSSize = OverviewParts.narrow) async throws {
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
        source.apply(rows: rows, error: nil)
        layout.apply(.open(Self.panelID))
        body.frame = content.bounds
        body.autoresizingMask = [.width, .height]
        content.addSubview(body)
        await settle()
    }

    deinit { folder.remove() }

    var rows: OverviewRowsView { body.rows }
    var table: OverviewTable { body.rows.table }
    var config: OverviewConfig { model.config(Self.panelID) }
    var now: Int { wall.milliseconds }

    func apply(_ rows: [SessionRow]) async {
        source.apply(rows: rows, error: nil)
        await settle()
    }

    // Wait until the list has the values of the model now.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil(sourceLocation: sourceLocation) { [self] in
            body.rows.input == OverviewInput(model: model, panel: Self.panelID, look: look)
        }
        body.layoutSubtreeIfNeeded()
    }

    // MARK: - What it shows

    var shown: [String] { rows.shown(now: now) }

    // The name of the selected row, or its heading.
    var selected: String? {
        guard let spot = model.selectedSpot else { return nil }
        if case .group(let group) = spot { return "> \(group.title)" }
        let entry = rows.entries.first { if case .spot(spot, _) = $0 { true } else { false } }
        return entry.flatMap { rows.line($0, now: now) }?.name
    }

    func line(_ name: String) -> OverviewLine? {
        place(name).flatMap { rows.line(rows.entries[$0], now: now) }
    }

    func place(_ name: String) -> Int? { rows.place(name) }

    func look(_ name: String) -> OverviewRowLook? {
        place(name).flatMap {
            table.rowView(atRow: $0, makeIfNecessary: false) as? OverviewRowView
        }?
        .look
    }

    // Where a row is drawn now, in the coordinates of the list, or nil when it's scrolled away.
    func frame(_ name: String) -> NSRect? {
        body.layoutSubtreeIfNeeded()
        return place(name).flatMap { table.rowView(atRow: $0, makeIfNecessary: false) }
            .map { rows.convert($0.bounds, from: $0) }
            .flatMap { $0.intersects(rows.bounds) ? $0 : nil }
    }

    // MARK: - The pointer and the keys

    func point(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) -> NSPoint {
        rows.point(name, sourceLocation: sourceLocation)
    }

    func mouse(
        _ type: NSEvent.EventType, _ name: String, clicks: Int = 1,
        flags: NSEvent.ModifierFlags = []
    ) {
        table.send(type, at: point(name), clicks: clicks, flags: flags)
    }

    func click(_ name: String) {
        mouse(.leftMouseDown, name)
        mouse(.leftMouseUp, name)
    }

    func doubleClick(_ name: String) { table.doubleClick(at: point(name)) }

    // The pointer moves over the middle of the row, or leaves the list (nil).
    func hover(_ name: String?) {
        let place = name.map { point($0) } ?? NSPoint(x: -50, y: -50)
        guard
            let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: table.convert(place, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
                pressure: 0)
        else { return }
        if name == nil { table.mouseExited(with: event) } else { table.mouseMoved(with: event) }
    }

    func send(_ id: String, _ mods: Set<USKeyboard.Mod> = [], down: Bool = true) {
        guard
            let event = USKeyboard.keyEvent(
                down: down, id: id, mods: mods, isRepeat: false, window: window)
        else { return }
        window.sendEvent(event)
    }

    // How far the list is scrolled.
    var scrolled: CGFloat { rows.scrollView.contentView.bounds.minY }
}

extension OverviewRowsView {
    // From top to bottom: "# Idle" for a heading, "> Idle" for a folded one, and the name of a row.
    func shown(now: Int = 0) -> [String] {
        entries.compactMap { entry in
            switch entry {
            case .gap: nil
            case .heading(let group): (isFolded(group) ? "> " : "# ") + group.title
            case .spot: line(entry, now: now)?.name
            }
        }
    }

    // The place of the row with the name, or of the heading with the title.
    func place(_ name: String) -> Int? {
        entries.firstIndex { entry in
            if case .heading(let group) = entry { return group.title == name }
            return line(entry, now: 0)?.name == name
        }
    }

    // The middle of the row, in the coordinates of the table.
    func point(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) -> NSPoint {
        guard let place = place(name) else {
            Issue.record("There's no \(name) in \(shown()).", sourceLocation: sourceLocation)
            return .zero
        }
        let rect = table.rect(ofRow: place)
        return NSPoint(x: rect.midX, y: rect.midY)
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
