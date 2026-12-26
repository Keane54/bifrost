// What the app's test port (App/Bifrost/TestPortHandler.swift) reads from the window and presses in
// it, and the parts a run of the debug bench needs. A person can do each of these by hand, and only
// a Debug build has them.
#if DEBUG
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLive
import BifrostLook
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation
import Heimdall

// How a test port's install ended, once it has: nil inside means it's in.
@MainActor
private final class TestInstallEnd {
    var refusal: InstallRefusal??
}

// The shell, as the test port sees it.
@MainActor
public final class ShellTestPort {
    private let shell: Shell

    public init(_ shell: Shell) {
        self.shell = shell
    }

    // MARK: - The debug bench

    // The PTY manager of the chats, after the services found claude. The bench checks its claude.
    public var ptys: PTYManager? { shell.services.ptys }

    // The phase of the background motion (moving, paused or still), or none before the settings
    // open. The test port shows it, so a bench run shows that the background moves.
    public var backgroundPhase: String { shell.motion.map { "\($0.phase)" } ?? "none" }

    // The parts of the window for a run of the debug bench: the window, the canvas, the layout, the
    // chats, the PTY manager, the session IDs of the rows (sorted) and the motion of the
    // background.
    public func benchStage() -> BenchStage {
        let services = shell.services
        return BenchStage(
            window: shell.window.window, canvas: shell.canvas, layout: shell.layout,
            chats: shell.chats, ptys: { [weak services] in services?.ptys },
            sessionIds: { [weak services] in
                Set((services?.sessions.rows ?? []).map(\.sessionId)).sorted()
            },
            setMotion: { [weak shell] in shell?.benchMotion = $0 })
    }

    // MARK: - The test port

    // The Overview panels of the layout for the state of the test port, in the order of the
    // frames: for each panel, its ID, the ID of the active tab, the sort column and its
    // direction, and the rows of the active tab in view order (the ID and the name of each row).
    public var overviewsState: JSONValue {
        let panels = shell.layout.layout.frames.flatMap(\.panels).filter { $0.kind == .overview }
        return .array(
            panels.map { panel in
                let tab = shell.overviews.config(panel).activeTab
                let rows = shell.overviews.viewRows(panel).map { row -> JSONValue in
                    ["id": .string(row.sessionId), "name": .string(row.name)]
                }
                return [
                    "panel": .string(panel.text), "tab": .string(tab.id),
                    "sort": .string(tab.sort.column.rawValue),
                    "desc": .bool(tab.sort.descending), "rows": .array(rows),
                ]
            })
    }

    // The report of the import of this start for the state of the test port: the fields of the
    // marker file with no version. null when no import ran.
    public var importState: JSONValue {
        guard let report = shell.services.importReport else { return .null }
        return [
            "at": .int(report.at), "imported": .array(report.imported.map(JSONValue.string)),
            "kept": .array(report.kept.map(JSONValue.string)),
            "skipped": .object(report.skipped.mapValues(JSONValue.string)),
        ]
    }

    // The saved settings for the state of the test port: the fields of settings.json. null
    // before the settings store opens.
    public var settingsState: JSONValue {
        guard let settings = shell.services.settings?.settings,
            let fields = SettingsPatch.fields(of: settings)
        else { return .null }
        return .object(fields)
    }

    // The status of Live details for the state of the test port, as the live model has it: the
    // fields of LiveStatus. null before the first read.
    public var liveDetailsState: JSONValue {
        guard let status = shell.live.status else { return .null }
        return [
            "plugin": .string(status.plugin.rawValue), "modCurrent": .bool(status.modCurrent),
            "listening": .bool(status.listening), "liveSessions": .int(status.liveSessions),
            "claudeVersion": status.claudeVersion.map(JSONValue.string) ?? .null,
            "versionOk": .bool(status.versionOk),
            "error": status.error.map(JSONValue.string) ?? .null,
        ]
    }

    // The status of the skills for the state of the test port, as the live model has it: the
    // plugin, folderCurrent, the names of the skills and the error. null before the first read.
    public var skillsPluginState: JSONValue {
        guard let status = shell.live.skillsStatus else { return .null }
        return [
            "plugin": .string(status.plugin.rawValue), "folderCurrent": .bool(status.folderCurrent),
            "skills": .array(status.skills.map { .string($0.name) }),
            "error": status.error.map(JSONValue.string) ?? .null,
        ]
    }

    // The rows of the session list for the state of the test port, in the order of the list: the
    // session ID, the state, the pid or null, and listed (SessionRow.listedActive).
    public var sessionsState: JSONValue {
        .array(
            shell.services.sessions.rows.map { row -> JSONValue in
                [
                    "id": .string(row.sessionId), "state": .string("\(row.state)"),
                    "pid": row.pid.map { .int(Int($0)) } ?? .null,
                    "listed": .bool(row.listedActive),
                ]
            })
    }

    // Run the session command Resume on the row of the session for the test port, as the Resume
    // action does. The result is nil when the resume worked, else the text of the refusal.
    public func resumeSession(_ sessionId: String) async -> String? {
        guard let actions = shell.services.actions else {
            return ActionRefusal.claudeNotFound.message
        }
        do throws(ActionRefusal) {
            _ = try await actions.run(.resume(sessionId))
            return nil
        } catch {
            return error.message
        }
    }

    // Run an action of Live details (skills false) or of the skills (skills true) for the test
    // port, as the button of its section does, but with no confirm for Remove. The result is nil
    // when the action worked, else the text of the failure.
    public func runPluginAction(_ action: LiveAction, skills: Bool) async -> String? {
        await shell.live.runAction(action, skills ? .skills : .live)?.message
    }

    // Change the settings with the patch of a request of the test port, in one edit of the
    // settings store (SettingsPatch). The result is nil when the edit saved, else the reason
    // for the answer. A refused patch changes nothing.
    public func changeSettings(_ patch: [String: JSONValue]) async -> String? {
        do throws(SettingsPatchRefusal) {
            guard let store = shell.services.settings else { throw .notOpen }
            let change = try SettingsPatch(patch, settings: store.settings)
            do throws(SettingsError) {
                try await store.edit { change.apply(to: &$0) }
            } catch {
                throw .notSaved(error)
            }
            return nil
        } catch {
            return error.message
        }
    }

    // The Event log for the state of the test port: the number of entries and the texts of the
    // newest 5 (TestPortMessage.events).
    public var eventsState: JSONValue { TestPortMessage.events(shell.services.eventLog.entries) }

    // The Usage HUD for the state of the test port: the bars and the source line of now. The
    // values hold no token.
    public var usageState: JSONValue {
        let view = UsageView.of(
            shell.services.registry?.usage, now: shell.services.now().millisecondsSince1970,
            account: shell.services.poller?.value, zone: .autoupdatingCurrent)
        return TestPortMessage.usage(bars: view.bars, source: view.source.sentence)
    }

    // The Reviews panel: the rows of both tabs, the consent of the automatic rounds and the
    // problem line (TestPortMessage.reviews).
    public var reviewsState: JSONValue {
        let snapshot = ReviewsParts.snapshot(
            settings: shell.services.settings?.settings, parts: shell.services.reviews,
            claudeMissing: shell.services.sessions.status == .claudeNotFound)
        let parts = shell.services.reviews
        return TestPortMessage.reviews(
            snapshot, consent: parts?.consents[.autoFix], round: { parts?.round(of: $0) })
    }

    // The rows that the Watchlist shows, in watch order, or null while it is in no frame.
    public var watchlistState: JSONValue {
        guard let panel = shell.watchlist.shown else { return .null }
        return TestPortMessage.rows(panel.input?.rows ?? [])
    }

    // The release notes dialog: null while it does not show (ReleaseNotesHost.testPortState).
    public var releaseNotesState: JSONValue { shell.releaseNotes.testPortState(of: shell.dialogs) }

    // The Daily update: null with no service (DailyUpdateHost.testPortState).
    public var dailyUpdateState: JSONValue { shell.dailyUpdate.testPortState }

    // The level of the Performance monitor and its number of reasons.
    public var performanceState: JSONValue { shell.performance.testPortState }

    // The daily op of the test port (DailyUpdateHost.testPortOp).
    public func runDailyTest(_ action: TestDailyAction) -> String? {
        shell.dailyUpdate.testPortOp(action)
    }

    // The PR line of each Show Info panel in a frame: the panel ID and the PR
    // (TestPortMessage.pr).
    public var showInfoState: JSONValue {
        .array(
            shell.showInfo.models.map { model in
                [
                    "panel": .string(PanelID.showInfo(model.session).text),
                    "pr": TestPortMessage.pr(model.pr),
                ]
            })
    }

    // Why the test port cannot sort an Overview. The message is the error text of the answer.
    public enum OverviewSortRefusal: Error, Equatable {
        // The panel is not an Overview in a frame.
        case notOpen
        // The active tab hides the column, so its header is not there to click.
        case hiddenColumn

        public var message: String {
            switch self {
            case .notOpen: "the Overview is not open"
            case .hiddenColumn: "the column is not visible in the active tab"
            }
        }
    }

    // Sort the active tab of the Overview panel by the column, as a click on its header does: a
    // new column sorts in its first direction, and the sort column changes its direction. A
    // panel that is not in a frame, or a column that the active tab hides, gives a refusal and
    // changes nothing.
    public func sortOverview(
        _ panel: PanelID, by column: OverviewColumn
    ) throws(OverviewSortRefusal) {
        guard panel.kind == .overview, shell.overviews.isOpen(panel) else { throw .notOpen }
        let tab = shell.overviews.config(panel).activeTab
        guard tab.columns.contains(column) else { throw .hiddenColumn }
        shell.overviews.update(panel, .sortBy(tab.id, column))
    }

    // The session actions for the state of the test port: the selected ID, the notice line and
    // the error line of the runner, whether a dialog shows, and the IDs of the rows with an
    // action that did not end, in the order of the rows. Before the runner, the lines are null
    // and no row runs.
    public var actionsState: [String: JSONValue] {
        let rows = shell.services.registry?.rows ?? []
        let runner = shell.runner
        let running = runner.map { runner in rows.filter { runner.isRunning($0.sessionId) } } ?? []
        return [
            "selected": shell.selection.selectedId.map(JSONValue.string) ?? .null,
            "notice": runner?.messages.notice.map(JSONValue.string) ?? .null,
            "error": runner?.messages.error.map(JSONValue.string) ?? .null,
            "dialog": .bool(shell.dialogs.isOpen),
            "running": .array(running.map { .string($0.sessionId) }),
        ]
    }

    // Run the action of a request of the test port, with the answers to its dialogs
    // (TestActionDriver). The result is nil at the end of the run, else the reason for the
    // answer.
    public func runTestAction(_ action: TestAction) async -> String? {
        guard let runner = shell.runner else { return "the session actions need claude" }
        return await TestActionDriver.run(action, on: runner, clock: shell.services.clock)
    }

    // Type the text into the session, as the send box does. The result is nil at the end of the
    // send, else the reason for the answer.
    public func sendTestText(_ session: SessionID, _ text: String) async -> String? {
        guard let runner = shell.runner else { return "the session actions need claude" }
        return await TestActionDriver.send(text, to: session, on: runner)
    }

    // Opens Settings at the page with this ID, for the screenshot copy. nil once it shows, else
    // why not.
    public func openTestSection(_ id: String) -> String? {
        guard let page = SettingsPage(rawValue: id) else { return "there's no such section" }
        guard let model = shell.settingsModel else { return "the settings haven't opened yet" }
        model.open(SettingsTarget(page))
        guard model.navigator.page == page else {
            return "Settings didn't open, as a save is under way"
        }
        return nil
    }

    // Makes the window width by height points with its top left corner where it was, moved in
    // as far as it takes to stay on its screen (TestPortMessage.windowFrame), for the
    // screenshot copy. nil once it's that size, else why not.
    public func sizeTestWindow(width: Int, height: Int) -> String? {
        let shown = shell.window.window
        guard let screen = shown.screen ?? NSScreen.main else {
            return "the window isn't on a screen"
        }
        let bounds = { (rect: NSRect) in
            WindowBounds(
                x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width),
                height: Double(rect.height))
        }
        guard
            let frame = TestPortMessage.windowFrame(
                width: width, height: height, current: bounds(shown.frame),
                visible: bounds(screen.visibleFrame))
        else { return "the window can't be \(width) by \(height) points on its screen" }
        shown.setFrame(
            NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
            display: true)
        return nil
    }

    // Moves and sizes the frame that holds the panel, as a drag would, for the screenshot copy.
    // The layout keeps the frame inside the canvas, so a rect bigger than it fills it. nil once
    // it's done, else why not.
    public func setTestFrame(_ panel: PanelID, _ rect: LayoutRect) -> String? {
        guard let frame = shell.layout.layout.frame(of: panel) else {
            return "the panel isn't open"
        }
        guard !frame.locked, !frame.minimised else { return "the panel's frame can't move" }
        shell.layout.apply(.setRect(frame.id, rect))
        return nil
    }

    // MARK: - The Reviews panel and the review window

    // The reviews op of the test port: a click on Review or Pause of the row of the PR, as the
    // button or the menu item of the row runs it (ReviewsPanelModel.choose). The click acts only
    // while the row of now offers the item. The result is nil after the click, else the reason
    // for the answer.
    public func runReviewsTest(_ action: TestReviewsAction, pr text: String) -> String? {
        guard let pr = PRKey(text: text) else { return "\(text) is not the key of a pull request" }
        let links = shell.reviews.links
        let snapshot = links.snapshot()
        guard let row = (snapshot.toReview + snapshot.mine).first(where: { $0.id == pr }) else {
            return "the Reviews panel has no row for \(text)"
        }
        let (item, command): (ReviewsMenuItem, ReviewsCommand) =
            switch action {
            case .review: (.review, .review(pr))
            case .pause: (.pause, .pause(pr))
            }
        guard ReviewsMenu.items(row, hasSession: links.session(pr) != nil).contains(item) else {
            return "the row of \(text) has no \(action.rawValue) item now"
        }
        links.run(command)
        return nil
    }

    // Opens the review window at the pull request for the test port. nil once it's open, else why
    // not. What it shows comes after that, in reviewWindowState.
    public func openTestReview(_ pr: String, tab: String) -> String? {
        guard let section = ReviewSection.allCases.first(where: { "\($0)" == tab }) else {
            return "there's no such tab"
        }
        guard let key = PRKey(text: pr), shell.services.reviews?.watcher?.queue[key] != nil else {
            return "\(pr) isn't in the list of the review window"
        }
        shell.openReviewWindow()
        shell.reviewWindow?.page.open(key)
        shell.reviewWindow?.page.section = section
        return nil
    }

    // What the review window shows, or null when it's closed: how many pull requests each group
    // has, and the pull request that's open with its tab, its files and its conversations.
    // problems has what the window couldn't read, or only a part of, so it's empty when all is
    // well. It means nothing while it's loading.
    public var reviewWindowState: JSONValue {
        guard let page = shell.reviewWindow?.page else { return .null }
        let (list, facts, files) = (page.list, page.facts, page.files)
        let groups = PRGroup.allCases.map { group in
            ("\(group)", JSONValue.int(list.queue.rows.count { $0.group == group }))
        }
        // Only Files always asks for the comparison.
        let isLoading =
            facts.head == nil || facts.talk == nil || files.changes == .loading
            || page.section == .files && files.changes == .none
        return [
            "groups": .object(Dictionary(uniqueKeysWithValues: groups)),
            "pr": page.pr.map { .string($0.text) } ?? .null, "tab": .string("\(page.section)"),
            "loading": .bool(isLoading),
            "files": files.comparison.map { .int($0.files.count) } ?? .null,
            "conversations": facts.talk?.value.map { .int($0.threads.count) } ?? .null,
            "problems": .array(Self.testProblems(page).map(JSONValue.string)),
        ]
    }

    private static func testProblems(_ page: ReviewPage) -> [String] {
        let (list, facts, files) = (page.list, page.facts, page.files)
        var problems: [String] = []
        func add(_ what: String, if isTrue: Bool = true, _ why: String? = nil) {
            if isTrue { problems.append(why.map { "\(what): \($0)" } ?? what) }
        }
        add("list", if: list.problem != nil || list.queue.isPart, list.problem?.message)
        switch facts.head {
        case .unread(let why)?: add("pull request", why)
        case .whole(let head, _)?, .part(let head, _)?:
            let checks = head.read.checks
            add("pull request", if: head.isPart || facts.isHeadOld)
            add("checks", if: checks.rollup == .unread || checks.cut || !checks.onHead)
        case nil: break
        }
        switch facts.talk {
        case .unread(let why)?: add("conversations", why)
        case .part?: add("conversations", "only a part")
        case .whole?: add("conversations", if: facts.isTalkOld)
        case nil: break
        }
        add("files", if: files.changes == .failed || files.couldntChange, files.problem)
        add("files", if: files.whyAll != nil, files.whyAll)
        for path in files.unloaded.union(files.comparison?.unread ?? []).sorted() {
            add("file", path)
        }
        add("draft", if: page.pr.flatMap(page.links.draftTrouble) != nil)
        return problems
    }

    // MARK: - The modules

    // The ops of the screenshot copy, which only a test home takes (TestPortRequest.needsTestHome).
    // They press what the user would press, so Heimdall's panel still asks and still waits for an
    // item to settle before a press counts.

    // Install from folder… with the folder in place of the picker. The install asks in
    // Heimdall's panel as usual, so this waits up to 10 s for that and answers nil once the
    // approval shows, or with why the install ended first. The install itself goes on until the
    // approval's answered.
    public func installTestModule(_ path: String) async -> String? {
        guard let installed = shell.modules.installed, let desk = shell.modules.heimdall?.desk
        else {
            return "this build has no module host"
        }
        let end = TestInstallEnd()
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        Task { end.refusal = .some(await installed.installFromFolder(folder)) }
        for _ in 0..<100 {
            if let refusal = end.refusal {
                return refusal.map { $0.text ?? "the install was called off" }
            }
            if case .approval(let request)? = desk.current?.kind, request.kind == .install {
                return nil
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "the install didn't ask in Heimdall's panel within 10 s"
    }

    // Allow, Save or Cancel in Heimdall's panel, through the panel as its buttons go, so a press
    // before the item has shown for the settle time does nothing and says so, and ticks in the
    // channel picker by name. nil once it's done, else why not.
    public func runHeimdallTest(_ action: TestHeimdallAction) -> String? {
        guard let panels = shell.modules.heimdall else { return "this build has no module host" }
        guard let item = panels.desk.current else { return "Heimdall's panel shows nothing" }
        switch (action, item.kind) {
        case (.allow, .approval): panels.answer(true, item: item.id)
        case (.save, .channels): panels.savePick(item: item.id)
        case (.cancel, .channels): panels.cancelPick(item: item.id)
        case (.cancel, .link), (.cancel, .linkRefused): panels.answerLink(false, item: item.id)
        case (.cancel, .discuss): panels.cancel(item: item.id)
        case (.tick(let names), .channels): return tickTestChannels(names, panels: panels)
        default: return "Heimdall's panel has no such button for what it shows"
        }
        guard panels.desk.current?.id != item.id else {
            return "Heimdall's panel didn't take it, as it hasn't shown long enough or can't yet"
        }
        return nil
    }

    // Ticks the channels with these names in the picker that shows, leaving any already ticked
    // as they are. A name the list doesn't have ticks nothing.
    private func tickTestChannels(_ names: [String], panels: HeimdallPanels) -> String? {
        guard let picker = panels.pickerForTest else { return "the picker's list hasn't loaded" }
        guard let ids = TestPortMessage.channelIDs(named: names, in: picker.channels) else {
            return "the picker doesn't list one of those channels"
        }
        for id in ids where !picker.ticked.contains(id) { panels.toggle(id, item: picker.item) }
        let ticked = panels.pickerForTest?.ticked ?? []
        return ids.allSatisfy(ticked.contains) ? nil : "the picker can't tick that many channels"
    }

    // Connect Slack or Disconnect, as the buttons in Settings > Modules do. Each waits on the
    // browser or Slack, so it runs in its own task and the state shows how it went.
    public func runSlackTest(_ action: TestSlackAction) -> String? {
        guard let account = shell.modules.slackAccount else {
            return "this build has no Slack account"
        }
        let links = ShellModules.slackLinks(account)
        switch action {
        case .connect: links.connect()
        case .disconnect: links.disconnect()
        }
        return nil
    }

    // The fields a test home's state adds (TestPortMessage.testHomeFields), and none without a
    // test home.
    public func testHomeState(testHome: URL?) async -> [String: JSONValue] {
        guard testHome != nil else { return TestPortMessage.testHomeFields(nil) }
        let heimdall = shell.modules.heimdall
        var parts = TestHomeParts(
            windowNumber: shell.window.window.windowNumber, hasHeimdall: heimdall != nil,
            shows: heimdall?.desk.current.map { Self.testPanelItem($0.kind) },
            channelsLoaded: heimdall?.channelsLoaded ?? false)
        if let slackAccount = shell.modules.slackAccount {
            parts.slack = Self.testSlackStatus(slackAccount.state)
            if let core = shell.modules.core, let reader = core.slackService.parts?.reader {
                let channels = Set(core.lists.modules.flatMap { core.channels(of: $0.id) })
                for channel in channels {
                    parts.cached[channel] = await reader.cachedCount(channel)
                }
            }
        }
        return TestPortMessage.testHomeFields(parts)
    }

    private static func testPanelItem(_ kind: DeskItem.Kind) -> TestPanelItem {
        switch kind {
        case .approval: .approval
        case .channels: .channels
        case .link, .linkRefused: .link
        case .discuss: .discuss
        case .clearData: .clearData
        }
    }

    private static func testSlackStatus(_ state: SlackAccount.State) -> TestSlackStatus {
        switch state {
        case .notConnected: .notConnected
        case .waiting: .waiting
        case .connected: .connected
        case .needsConnect: .signedOut
        }
    }
}
#endif
