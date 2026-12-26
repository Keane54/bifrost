// The model of the Overview panels (docs/behaviour/overview.md): the config of each Overview, the
// rows of its active tab and the actions of a row. All Overview panels share one model, so they
// share the selection (SelectionModel) and the rows of the session list. The Watchlist panel uses
// the same model for the rows, the selection, the Row flash setting, the icons of the terminal
// apps and the actions of a row (WatchlistPanels).
//
// The configs live in ui-state.json. config(_:) reads the UI state store at each call, and
// update(_:_:) and edit(_:_:) change one config inside store.change, so no copy of a config waits
// to be written back. Only this model writes the Overview configs. The store is observable, so a
// view that reads a config sees each change.
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class OverviewModel {
    @ObservationIgnored private let store: UIStateStore
    // The rows of the session list: the one place of the rows.
    @ObservationIgnored package let sessions: SessionListModel
    @ObservationIgnored package let selection: SelectionModel
    // The layout of the window: a row with an open chat has the hover colour.
    @ObservationIgnored package let layout: WindowLayoutModel
    // The clock of the age timers of the tables.
    @ObservationIgnored package let clock: any Clock<Duration>
    // The wall time of the age texts.
    @ObservationIgnored package let now: () -> Date

    // The Row flash setting: the box of a row flashes while the setting is on. The app sets it
    // at each change of the setting.
    package var rowFlash = true
    // Opens the chat of a session. The action runner gives its Open (ActionRunner.attach). The
    // default opens the chat of an owned session that is not parked, and opens nothing for another
    // row. open(_:) with a spot knows the sessions in a terminal too.
    @ObservationIgnored package var open: (String) -> Void
    // A right-click on a row: the row, the click point in the rows view, and the rows view. The
    // action runner shows the row menu there (ActionRunner.attach and RowMenu.show).
    @ObservationIgnored
    package var showRowMenu: (SessionRow, NSPoint, NSView) -> Void = { _, _, _ in }
    // The Bifrost menu of the window: the tab menu of each Overview shows on it. The canvas sets
    // it when it gets the model. With no menu, a right-click on a tab does nothing.
    @ObservationIgnored package weak var menu: BifrostMenu?
    // The icon of the app that shows a row (SessionIconRules.holder), or nil. The shell gives
    // it at the init. The tables read it during their observation, so a new closure, a new icon
    // or a new app of a row shows at once.
    package var appIcon: (SessionRow) -> AppIcon?
    // The New session starts that run, in their order (SessionStarter.starting). The action runner
    // gives it when it links to the Overviews. The tables read it during their observation.
    package var starting: () -> [StartingSession] = { [] }
    // The notice of the actions, the error of the actions and of the failed sends
    // (ActionMessages.error), and its close. The action runner gives them when it links to the
    // Overviews.
    package var actionNotice: () -> String? = { nil }
    package var actionError: () -> String? = { nil }
    @ObservationIgnored package var closeActionError: () -> Void = {}

    // The part that shows the selected session, for the details of each Overview
    // (OverviewDetails). It comes with the action runner, and until then there's no Details button.
    package var selectedItem: () -> SelectedItemPanels? = { nil }
    // Show the agents of a session and go into their list, or hide them. The same part sets it.
    @ObservationIgnored package var showAgents: (_ sessionId: String) -> Void = { _ in }
    // Go to the terminal of a session that runs outside Bifrost. The action runner gives it.
    @ObservationIgnored package var openTerminal: (String) -> Void = { _ in }
    // The keys of now, for the line at the bottom. The app sets them at each change.
    package var keys = KeyMap.defaults
    // Run the command of a key, for the buttons at the bottom. The key commands give it.
    @ObservationIgnored package var run: (KeySlot) -> Void = { _ in }
    // The pull requests that need the user, and the window they open in. The app gives both, and
    // sets the first only when it changed, as counting them on every read would cost too much.
    package var pulls: PullsWaiting?
    @ObservationIgnored package var openPulls: () -> Void = {}
    // A line above the table that was selected, and the session to go back to when the lines go,
    // which was selected before the first of them.
    private var chosen: OverviewSpot?
    @ObservationIgnored private var before: String?
    // The row of the last single click. A selection by anything else clears it.
    @ObservationIgnored var clickedRow: String?
    // The last alert that a key went to. Its box can be gone by the next press.
    @ObservationIgnored private var lastAlert: OverviewTop.Alert?
    // The sessions of the recent activity whose events show.
    package private(set) var openRecent: Set<String> = []
    // What Next alert says, for a few seconds.
    private let notice: TimedLine

    package init(
        store: UIStateStore, sessions: SessionListModel, selection: SelectionModel,
        layout: WindowLayoutModel, clock: any Clock<Duration>, now: @escaping () -> Date,
        appIcon: @escaping (SessionRow) -> AppIcon? = { _ in nil }
    ) {
        self.appIcon = appIcon
        self.store = store
        self.sessions = sessions
        self.selection = selection
        self.layout = layout
        self.clock = clock
        self.now = now
        notice = TimedLine(time: .seconds(4), clock: clock)
        open = { [sessions, layout] id in
            guard let row = sessions.rows.first(where: { $0.sessionId == id }),
                row.isOwnedAndNotParked
            else { return }
            layout.openChat(id)
        }
    }

    // The config of the Overview panel. A panel with no saved config, or with a config that the
    // parse refuses, has the standard config.
    package func config(_ panel: PanelID) -> OverviewConfig {
        store.state.overviewConfig(panel)
    }

    // Apply the action to the config of the Overview panel and save the result. An action that
    // changes nothing writes nothing.
    package func update(_ panel: PanelID, _ action: OverviewAction) {
        edit(panel) { $0.apply(action) }
    }

    // Change the config of the Overview panel with a rule that gives a whole config, for example
    // a filter rule of OverviewSettingsRules, and save the result. The change gets the config of
    // now inside the change of the store, so no copy of a config that a view read earlier is
    // written back. A change with no effect writes nothing. Only an Overview panel has a config.
    package func edit(_ panel: PanelID, _ change: (inout OverviewConfig) -> Void) {
        store.change { $0.updateOverview(panel, change) }
    }

    // True while the Overview panel is in a frame, also in a minimised frame or a back tab.
    package func isOpen(_ panel: PanelID) -> Bool {
        layout.layout.frame(of: panel) != nil
    }

    // The rows of the active tab of the Overview panel: the filter, then the sort.
    package func viewRows(_ panel: PanelID) -> [SessionRow] {
        OverviewRows.view(sessions.rows, tab: config(panel).activeTab)
    }

    // MARK: - Above the table

    // What stands above the rows of every Overview, whatever its filters.
    package var top: OverviewTop {
        OverviewTop(
            rows: sessions.rows, starting: starting(), pulls: pulls, recent: sessions.recent)
    }

    // How many sessions and starts can't go on without the user, for the dot of the Overview
    // button and the number on the Dock icon. They're the ones in Requires attention, without the
    // pull requests.
    package var blocked: Int {
        OverviewTop(rows: sessions.rows, starting: starting()).asks.count
    }

    // The selected line above the table, or nil when a row is selected or nothing is. A line that
    // went leaves its session selected, and another selection of the session wins from the line.
    package var spot: OverviewSpot? {
        guard let chosen, chosen.session == selection.selectedId, top.spots.contains(chosen) else {
            return nil
        }
        return chosen
    }

    // The selected line or row.
    package var selectedSpot: OverviewSpot? { spot ?? selection.selectedId.map(OverviewSpot.row) }

    package func select(_ spot: OverviewSpot) {
        notice.clear()
        clickedRow = nil
        switch selectedSpot {
        case .row(let session), .ask(let session): before = session
        case nil: before = nil
        case .trust, .pulls, .recent, .recentSession: break
        }
        choose(spot)
    }

    private func choose(_ spot: OverviewSpot) {
        if case .row = spot { chosen = nil } else { chosen = spot }
        selection.selectedId = spot.session
    }

    // Open what the line or the row is about: the trust panel, the pull requests, or the session.
    package func open(_ spot: OverviewSpot) {
        if spot == .trust { return layout.apply(.open(.trust)) }
        if spot == .pulls { return openPulls() }
        guard let session = spot.session else { return }
        let row = sessions.rows.first { $0.sessionId == session }
        if row?.kind == .external { openTerminal(session) } else { open(session) }
    }

    package func toggleRecent(_ session: String) {
        if openRecent.remove(session) == nil { openRecent.insert(session) }
    }

    private var selectedRow: SessionRow? {
        sessions.rows.first { $0.sessionId == selection.selectedId }
    }

    // Clear the selected line of the recent activity, or all of it with its heading. The selection
    // goes to the next line, or the one before at the end, so a second D never clears them all.
    // With no line left it goes to the heading, or back to the session it came from when that went
    // too.
    package func dismiss() {
        var place = 0
        switch spot {
        case .recent: return dismissAll()
        case .recentSession(let session):
            place = top.recent?.sessions.firstIndex { $0.id == session } ?? 0
            sessions.dismissRecent(session)
            openRecent.remove(session)
        case .trust, .ask, .pulls, .row, nil:
            // The error of a session that ended in the middle of a turn goes, or the box of a
            // finished one. The row stays.
            guard let row = selectedRow else { return }
            if row.endedUnexpectedly { return sessions.dismissEnded(row.sessionId) }
            return look(row.sessionId)
        }
        notice.clear()
        guard let recent = top.recent else { return leaveRecent() }
        let left = recent.sessions
        choose(left.isEmpty ? .recent : .recentSession(left[min(place, left.count - 1)].id))
    }

    // Clear all of the recent activity. A selection anywhere else stays.
    package func dismissAll() {
        let wasThere =
            switch spot {
            case .recent, .recentSession: true
            case .trust, .ask, .pulls, .row, nil: false
            }
        sessions.dismissRecent()
        if wasThere { leaveRecent() } else { openRecent = [] }
    }

    private func leaveRecent() {
        openRecent = []
        chosen = nil
        selection.selectedId = before
    }

    // Somebody looked at the session, so the box of its finished turn goes. The place of that
    // alert is kept first, as the next one goes on from there.
    package func look(_ session: String) {
        guard let row = sessions.rows.first(where: { $0.sessionId == session }),
            row.alert.goesWithALook
        else { return }
        let alert = top.alerts(rows: sessions.rows).first { $0.spot.session == session }
        lastAlert = alert ?? lastAlert
        sessions.markSeen(session)
    }

    // MARK: - The next alert

    package static let noAlerts = "No alerts."

    // The alert after the one that's selected, out of those that fit. The selected session often
    // has none any more, as the user has just dealt with it, so then it goes on from the last one
    // that a key went to. From anywhere else it starts at the top, and after the last one too.
    private func alertAfterSelected(
        where fits: (OverviewTop.Alert) -> Bool = { _ in true }
    ) -> OverviewTop.Alert? {
        let alerts = top.alerts(rows: sessions.rows)
        let selected = selectedSpot
        // From a chat the row of its session is selected, also when it has a line above the table.
        func isSelected(_ alert: OverviewTop.Alert) -> Bool {
            alert.spot == selected
                || alert.spot.session != nil && alert.spot.session == selected?.session
        }
        let place =
            alerts.first(where: isSelected) ?? lastAlert.flatMap { isSelected($0) ? $0 : nil }
        let fitting = alerts.filter(fits)
        let next = place.flatMap { place in fitting.first { $0.comes(after: place) } }
        return next ?? fitting.first
    }

    // Select the next alert that has a chat or a terminal to go to, for the caller to open. The
    // pull requests aren't one of them. nil when there's none.
    package func nextAlertToOpen() -> OverviewSpot? {
        guard let next = alertAfterSelected(where: { $0.canOpen && $0.spot != .pulls }) else {
            notice.show(Self.noAlerts, id: 0, untilHidden: false)
            return nil
        }
        lastAlert = next
        select(next.spot)
        return next.spot
    }

    // Select the next thing that needs the user. The Overview changes to a tab that has the row, or
    // says so when none does.
    package func selectNextAlert(_ panel: PanelID?) {
        guard let alert = alertAfterSelected() else {
            return notice.show(Self.noAlerts, id: 0, untilHidden: false)
        }
        lastAlert = alert
        let next = alert.spot
        guard next != selectedSpot else {
            return notice.show("No other alerts.", id: 0, untilHidden: false)
        }
        select(next)
        guard case .row(let session) = next, let panel,
            !viewRows(panel).contains(where: { $0.sessionId == session })
        else { return }
        let tab = config(panel).tabs.first { tab in
            OverviewRows.filter(sessions.rows, tab.filter).contains { $0.sessionId == session }
        }
        if let tab { return update(panel, .activate(tab.id)) }
        let name = withoutHiddenCharacters(selectedRow?.name ?? session)
        notice.show("No tab shows \(name).", id: 0, untilHidden: false)
    }

    // True when the Overview shows what's selected: a row of its tab, a line above the table, or
    // the session in its details.
    package func showsSelection(_ panel: PanelID) -> Bool {
        guard let id = selection.selectedId else { return spot != nil }
        return detailsInView == panel || top.spots.contains { $0.session == id }
            || viewRows(panel).contains { $0.sessionId == id }
    }

    // The text that takes the place of the keys at the bottom for a while, or nil.
    package var noticeText: String? { notice.text }

    // What the keys at the bottom are about.
    package var hintSubject: KeyHints.Subject {
        switch selectedSpot {
        case nil: return .none
        case .trust: return .ask(button: "Open")
        case .pulls: return .pulls
        case .recent: return .recent
        case .recentSession(let session):
            return .recentSession(isOpen: openRecent.contains(session))
        case .ask(let session):
            return .ask(button: top.asks.first { $0.id == session }?.button ?? "Open")
        case .row(let session):
            guard let row = sessions.rows.first(where: { $0.sessionId == session }) else {
                return .none
            }
            let canMessage =
                row.isOwnedAndNotParked && row.shortId != nil && !row.alert.blocksPrompt
            return .session(
                hasAgents: !row.activity.agents.isEmpty, canMessage: canMessage,
                canOpen: row.canOpen,
                canDismiss: row.endedUnexpectedly || row.alert.goesWithALook)
        }
    }

    // MARK: - The rows

    // The starts that each Overview tab shows as Starting rows after its rows: each start whose
    // row is not in the session list yet. The filters of a tab do not apply to them.
    package var startingRows: [StartingSession] {
        StartingSession.shown(starting(), rows: sessions.rows)
    }

    // The notice and the error of the actions while no frame shows the Selected Item panel or the
    // details of an Overview, which is where they usually show, so neither is ever out of sight or
    // there twice.
    package var unseenActionNotice: String? { showsActions ? actionNotice() : nil }
    package var unseenActionError: String? { showsActions ? actionError() : nil }

    private var showsActions: Bool {
        let frame = layout.layout.frame(of: .selectedItem)
        return (frame == nil || frame?.active != .selectedItem || frame?.minimised == true)
            && detailsInView == nil
    }

    // The sessions whose chat is in a frame, also in a tab that is not active.
    package var openChats: Set<SessionID> {
        var sessions = Set<SessionID>()
        for frame in layout.layout.frames {
            for case .chat(let session) in frame.panels { sessions.insert(session) }
        }
        return sessions
    }

    // The wall time of now in milliseconds since 1970, the time form of a row (row D1 of the
    // registry).
    package var nowMilliseconds: Int { now().millisecondsSince1970 }
}
