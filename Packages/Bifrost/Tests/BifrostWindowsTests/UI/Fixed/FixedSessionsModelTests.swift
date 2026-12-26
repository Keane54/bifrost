// The Fixed layout's sessions column: the groups with their lines, a pick, New session with its
// label and its dialog, the runner's notice and error, the Settings button with its dot and the
// row menu on a right-click.
import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostSettings
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostWindows

// What the column gets from the shell that a test changes or counts: the Settings dot and the
// opens of Settings.
@MainActor
private final class ColumnShell {
    var dot: SideBarDot?
    private(set) var settingsOpened = 0

    func openSettings() { settingsOpened += 1 }
}

// The column on the harness, with the Fixed layout's model on the harness's selection and store.
// With runner false, the column has no runner yet, and with no menu a right-click shows nothing.
@MainActor
private final class Column {
    let h: ActionsHarness
    let fixed: FixedLayoutModel
    let shell: ColumnShell
    let model: FixedSessionsModel

    init(_ h: ActionsHarness, runner withRunner: Bool = true, menu: BifrostMenu? = nil) {
        self.h = h
        fixed = FixedLayoutModel(selection: h.selection, store: h.store)
        let shell = ColumnShell()
        self.shell = shell
        let runner = withRunner ? h.runner : nil
        model = FixedSessionsModel(
            fixed: fixed, list: h.list, selection: h.selection, runner: { runner }, look: h.look,
            menu: { menu }, settingsDot: { shell.dot }, openSettings: { shell.openSettings() })
    }
}

private func isStart(_ item: FixedItem) -> Bool {
    if case .starting = item { return true }
    return false
}

@MainActor
@Suite("the Fixed layout's sessions column", .serialized, .testTimeLimit, .tags(.window))
struct FixedSessionsModelTests {
    // The column words the list's state as the Overview does: nothing while it starts, so "No
    // sessions yet." never flashes before the first poll, the Overview's error line for a failed
    // update (with its rows still there) or a missing claude, and "No sessions yet." only for a
    // list that loaded empty.
    @Test func theColumnShowsTheListStatusAsTheOverviewDoes() async throws {
        let source = FakeRowSource()
        let list = SessionListModel.reading(source)
        let selection = SelectionModel(list: list)
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = await UIStateStore.open(
            file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        let model = FixedSessionsModel(
            fixed: FixedLayoutModel(selection: selection, store: store), list: list,
            selection: selection, runner: { nil }, look: PanelLook(), menu: { nil },
            settingsDot: { nil }, openSettings: {})
        #expect(!model.saysNoSessions)
        #expect(model.listError == nil)
        source.apply(rows: [], error: nil)
        #expect(model.saysNoSessions)
        #expect(model.listError == nil)
        source.apply(rows: [], error: .emptyOutput)
        #expect(!model.saysNoSessions)
        expectEqual(model.listError, AgentListError.emptyOutput.message)
        source.apply(ids: [s1])
        source.apply(rows: source.rows, error: .noArray)
        expectEqual(model.groups.flatMap(\.items).count, 1)
        expectEqual(model.listError, AgentListError.noArray.message)
        list.claudeMissing()
        #expect(!model.saysNoSessions)
        expectEqual(model.listError, AgentListError.claudeNotFound.message)
    }

    // The rows land in their groups with the line under each name, and a New session start leads
    // Working until the list has its row, which then takes its place rather than showing twice.
    @Test func theGroupsFollowTheRowsAndTheStarts() async throws {
        let rows = [
            Entry.running(s1, status: .busy),
            Entry.running(s2, status: .waiting, waitingFor: "permission prompt"),
        ]
        let h = try await ActionsHarness(active: rows, all: [Entry.stopped(s3)])
        let c = Column(h)
        expectEqual(c.model.groups.map(\.group), [.needsYou, .working, .parked])
        expectEqual(c.model.groups, FixedSessionGroups.groups(h.list.rows, starting: []))
        expectEqual(c.model.sessionIds, [s2, s1, s3])
        let waiting = try #require(h.row(s2))
        let line = c.model.line(.row(waiting))
        expectEqual(line.sessionId, s2)
        expectEqual(line.subtitle, "Requires approval")
        expectEqual(line.dot, ThemeTokens.boxRed)
        #expect(line.app == nil)
        // The start shows while claude --bg runs.
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.hold(gate)
        h.calls.answerClaude { _ in startedOutput }
        c.model.newSession()
        let dialog = try h.newSessionDialog()
        dialog.apply(.cwd("/p"))
        dialog.apply(.name("bifrost-test-n"))
        dialog.apply(.model(.haiku))
        dialog.apply(.mode(.plan))
        await dialog.submit()
        await gate.waitUntilHolding()
        let start = StartingSession(id: 1, name: "bifrost-test-n", cwd: "/p")
        let busy = try #require(h.row(s1))
        expectEqual(c.model.groups.map(\.group), [.needsYou, .working, .parked])
        expectEqual(c.model.groups[1].items, [.starting(start), .row(busy)])
        let starting = c.model.line(.starting(start))
        #expect(starting.sessionId == nil)
        // With nothing picked, a start still isn't the picked line.
        #expect(c.model.selectedId == nil)
        #expect(!c.model.isPicked(starting))
        expectEqual(starting.subtitle, CellContent.startingText)
        expectEqual(starting.dot, ThemeTokens.textDim)
        // Claude Code lists the new job, so its row shows and the start doesn't.
        h.deps.lists.active = rows + [Entry.running(newId, pid: nil)]
        gate.openAll()
        await waitUntil { h.row(newId) != nil }
        expectEqual(h.runner.starter.starting.map(\.shortId), ["4cb23c30"])
        #expect(!c.model.groups.flatMap(\.items).contains(where: isStart))
        #expect(c.model.sessionIds.contains(newId))
        h.deps.lists.active = rows + [Entry.running(newId, pid: 5151)]
        await h.deps.poll()
        await h.settle()
        #expect(h.runner.starter.starting.isEmpty)
    }

    // A click picks the session, so its chat comes to the front over a tab in the middle.
    @Test func aClickPicksTheSessionAndShowsItsChat() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        let c = Column(h)
        h.layout.router = c.fixed
        h.layout.apply(.open(.dailyUpdate))
        expectEqual(c.fixed.front, .panel(.dailyUpdate))
        #expect(c.model.selectedId == nil)
        c.model.click(s2)
        expectEqual(h.selection.selectedId, s2)
        expectEqual(c.model.selectedId, s2)
        let picked = try #require(h.row(s2))
        let other = try #require(h.row(s1))
        #expect(c.model.isPicked(c.model.line(.row(picked))))
        #expect(!c.model.isPicked(c.model.line(.row(other))))
        expectEqual(c.fixed.chatSession, SessionID(s2))
        expectEqual(c.fixed.front, .chat)
        expectEqual(c.fixed.opened, [.dailyUpdate])
    }

    // The keys that pick a row count the sessions from the top of the column, through its groups,
    // and bring the chat to the front as a click does. A number with no session does nothing.
    @Test func theRowKeysPickTheSessionsInTheOrderOfTheColumn() async throws {
        let rows = [
            Entry.running(s1, status: .busy),
            Entry.running(s2, status: .waiting, waitingFor: "permission"),
        ]
        let h = try await ActionsHarness(active: rows, all: [Entry.stopped(s3)])
        let c = Column(h)
        let commands = KeyCommands(
            layout: h.layout, sideBar: SideBarModel(layout: h.layout, store: h.store),
            selection: h.selection,
            overviews: .test(
                store: h.store, sessions: h.list, selection: h.selection, layout: h.layout),
            openChat: { _ in }, menu: { _ in })
        commands.fixedSessions = c.model
        h.layout.router = c.fixed
        for (key, session) in [("1", s2), ("2", s1), ("3", s3), ("4", s3)] {
            commands.run(keySlot("select-row.\(key):mod"))
            expectEqual(h.selection.selectedId, session, "\(key)")
        }
        // The session that's picked already comes back over a tab too.
        h.layout.apply(.open(.settings))
        commands.run(keySlot("select-row.3:mod"))
        expectEqual(c.fixed.front, .chat)
        // The first one has its approval and the second one finishes, so they swap.
        h.deps.lists.active = [Entry.running(s1), Entry.running(s2, status: .busy)]
        await h.deps.poll()
        expectEqual(c.model.groups.map(\.group), [.finished, .working, .parked])
        commands.run(keySlot("select-row.1:mod"))
        expectEqual(h.selection.selectedId, s1)
    }

    // The header of the chat has the same dot.
    @Test func theDotGoesWithTheGroup() {
        func dot(
            _ state: SessionState, _ activity: SessionActivity.State, _ alert: SessionAlert = .none
        ) -> TokenColour {
            var row = SessionRow.test(state: state)
            row.activity = SessionActivity(state: activity)
            row.alert = alert
            return FixedSessionsModel.dot(row)
        }
        expectEqual(dot(.working, .question), ThemeTokens.boxRed)
        expectEqual(dot(.parked, .error), ThemeTokens.boxRed)
        expectEqual(dot(.needsYou, .finished, .yellow(since: 1)), ThemeTokens.boxYellow)
        expectEqual(dot(.needsYou, .waitingForAgents, .yellow(since: 1)), ThemeTokens.textStrong)
        expectEqual(dot(.idle, .finished), ThemeTokens.textDim)
        expectEqual(dot(.parked, .parked), ThemeTokens.parked)
    }

    // With BIFROST_PICTURES=1, the column with sessions in every state, for a person to look at in
    // .build/pictures.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func picture() async throws {
        let now = Date()
        let start = now.millisecondsSince1970 - 4 * 60_000
        let source = FakeRowSource()
        func add(
            _ name: String, _ project: String, _ state: SessionState,
            _ activity: SessionActivity.State, _ alert: SessionAlert = .none, tool: String? = nil,
            agents: Int = 0
        ) {
            var row = SessionRow.test(
                sessionId: name, name: name, cwd: "/Users/o/demo/\(project)", state: state)
            row.alert = alert
            row.activity = SessionActivity(
                state: activity, since: start, lastActivityAt: start,
                tool: tool.map { ToolRun($0, since: start) },
                agents: (0..<agents).map { SessionAgent(id: "a\($0)") })
            source.apply(rows: source.rows + [row], error: nil)
        }
        add("fix-upload-retry", "web", .needsYou, .approval, .red(.prompt, since: start))
        add("flaky-login-test", "accounts", .needsYou, .question, .red(.question, since: start))
        add("image-sizes", "web", .error, .error, .red(.error, since: start))
        add("settings-copy", "app", .needsYou, .finished, .yellow(since: start))
        add("parser-rewrite", "parser", .working, .working, tool: "Bash")
        add("search-index", "search", .working, .working)
        add(
            "cache-warmup", "search", .needsYou, .waitingForAgents, .yellow(since: start),
            agents: 2)
        add("release-notes", "docs", .idle, .finished)
        add("query-plan", "search", .idle, .finished)
        add("old-migration", "accounts", .parked, .parked)
        let list = SessionListModel.reading(source)
        let selection = SelectionModel(list: list)
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = await UIStateStore.open(
            file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        let host = FixedSessionsView.host(
            FixedSessionsModel(
                fixed: FixedLayoutModel(selection: selection, store: store), list: list,
                selection: selection, runner: { nil }, look: PanelLook(), menu: { nil },
                settingsDot: { nil }, openSettings: {}, now: { now }))
        selection.selectedId = "parser-rewrite"
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 264, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        let frames = host.rootView.frames
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return frames.isPlaced("old-migration")
        }
        let image = try #require(
            Snapshot.image(of: host, background: NSColor(white: 0.1, alpha: 1)))
        let pictures = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: pictures.appending(path: "fixed-sessions.png"))
    }

    // The key for the next alert picks its session, also over a tab, and the column says so when
    // there's none.
    @Test func theNextAlertPicksItsSession() async throws {
        let waiting = Entry.running(s2, status: .waiting, waitingFor: "permission")
        let h = try await ActionsHarness(active: [Entry.running(s1), waiting])
        let c = Column(h)
        let commands = KeyCommands(
            layout: h.layout, sideBar: SideBarModel(layout: h.layout, store: h.store),
            selection: h.selection,
            overviews: .test(
                store: h.store, sessions: h.list, selection: h.selection, layout: h.layout),
            openChat: { _ in }, menu: { _ in })
        commands.fixedSessions = c.model
        commands.runner = h.runner
        h.layout.router = c.fixed
        h.layout.apply(.open(.dailyUpdate))
        commands.run(keySlot("next-alert:mod"))
        expectEqual(c.fixed.chatSession, SessionID(s2))
        expectEqual(c.fixed.front, .chat)
        #expect(c.model.notice == nil)
        h.deps.lists.active = [Entry.running(s1), Entry.running(s2, status: .busy)]
        await h.deps.poll()
        commands.run(keySlot("next-alert:mod"))
        expectEqual(c.model.notice, "No alerts.")
        expectEqual(c.fixed.chatSession, SessionID(s2))
    }

    // While the dialog shows, New session is off and a second click does nothing, not even the
    // runner's busy notice.
    @Test func newSessionOpensTheDialogOnce() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let c = Column(h)
        #expect(c.model.newSessionEnabled)
        c.model.newSession()
        let first = try h.newSessionDialog()
        #expect(!c.model.newSessionEnabled)
        c.model.newSession()
        #expect(try h.newSessionDialog() === first)
        #expect(c.model.notice == nil)
        first.cancel()
        #expect(!h.dialogs.isOpen)
        #expect(c.model.newSessionEnabled)
    }

    // Before the runner is there, New session is off and does nothing, and the rows still show.
    @Test func withNoRunnerNewSessionIsOff() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let c = Column(h, runner: false)
        #expect(!c.model.newSessionEnabled)
        expectEqual(c.model.newSessionLabel, "New session")
        c.model.newSession()
        #expect(!h.dialogs.isOpen)
        #expect(c.model.notice == nil)
        #expect(c.model.error == nil)
        expectEqual(c.model.sessionIds, [s1])
    }

    @Test func theRunnersNoticeAndErrorShow() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let c = Column(h)
        #expect(c.model.notice == nil)
        h.runner.messages.dialogBusy()
        expectEqual(c.model.notice, ActionMessages.busyNotice)
        // Warp opens a command file with claude's path, and the harness gives no path.
        h.values.apps = [InstalledApp(app: ProjectApp(id: .warp, label: "Warp"), path: "/W.app")]
        h.runner.run(.openInTerminal, s1)
        await h.settle()
        expectEqual(c.model.error, ActionRefusal.claudeNotFound.message)
        c.model.closeError()
        #expect(c.model.error == nil)
    }

    @Test func newSessionHasItsLabelAndTip() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let c = Column(h)
        expectEqual(c.model.newSessionLabel, "New session")
        expectEqual(c.model.newSessionTip, "New session")
    }

    @Test func theSettingsButtonOpensSettingsWithTheSideBarsDot() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let c = Column(h)
        #expect(c.model.settingsDot == nil)
        expectEqual(c.model.settingsTip, "Settings")
        c.shell.dot = SideBarDot(text: SideBarView.settingsAttention)
        expectEqual(c.model.settingsDot, SideBarDot(text: SideBarView.settingsAttention))
        expectEqual(c.model.settingsTip, SideBarView.settingsAttention)
        c.model.openSettings()
        expectEqual(c.shell.settingsOpened, 1)
    }

    // In a window, a right-click or a Control-click on a row shows that row's menu at the click
    // without picking it, and on a group's title there's no row to show one for.
    @Test func thePointerReachesTheRowUnderIt() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        let driver = MenuDriver()
        let c = Column(h, menu: driver.menu)
        let host = FixedSessionsView.host(c.model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            driver.menu.close()
            window.close()
        }
        window.contentView = host
        let frames = host.rootView.frames
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return frames.isPlaced(s1) && frames.isPlaced(s2)
            })
        let rect = try #require(frames.items[s2])
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, y: CGFloat)
            -> NSEvent?
        {
            var point = CGPoint(x: rect.midX, y: y)
            if !host.isFlipped { point.y = host.bounds.height - point.y }
            return NSEvent.mouseEvent(
                with: type, location: host.convert(point, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1)
        }
        let row = try #require(h.row(s2))
        let rowMenu = RowMenu.rows(row, runner: h.runner).map { $0.id ?? "-" }
        let right = try #require(event(.rightMouseDown, [], y: rect.midY))
        expectEqual(host.row(at: right), s2)
        host.rightMouseDown(with: right)
        #expect(driver.menu.isOpen)
        expectEqual(driver.menu.panels.first?.list.state.rows.map { $0.id ?? "-" }, rowMenu)
        #expect(h.selection.selectedId == nil)
        driver.menu.close()
        host.mouseDown(with: try #require(event(.leftMouseDown, .control, y: rect.midY)))
        #expect(driver.menu.isOpen)
        driver.menu.close()
        // The group's title sits just above its first row.
        let top = try #require(frames.items.values.map(\.minY).min())
        let title = try #require(event(.rightMouseDown, [], y: top - 6))
        #expect(host.row(at: title) == nil)
        #expect(!host.showMenu(title))
        #expect(!driver.menu.isOpen)
    }
}
