// The model of the Overview panels (docs/behaviour/overview.md): what each remembers, the list
// they all show, and the actions of a row. All Overview panels share one model, so they share the
// selection (SelectionModel) and the rows of the session list. The Watchlist panel uses the same
// model for the rows, the selection, the icons of the terminal apps and the actions of a row
// (WatchlistPanels).
//
// The configs live in ui-state.json. config(_:) reads the UI state store at each call, and
// edit(_:_:) changes one config inside store.change, so no copy of a config waits to be written
// back. Only this model writes the Overview configs. The store is observable, so a view that reads
// a config sees each change.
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
    @ObservationIgnored package let layout: WindowLayoutModel
    // The clock of the age timers of the lists.
    @ObservationIgnored package let clock: any Clock<Duration>
    // The wall time of the age texts.
    @ObservationIgnored package let now: () -> Date

    // Opens the chat of a session. The action runner gives its Open (ActionRunner.attach). The
    // default opens the chat of an owned session that is not parked, and opens nothing for another
    // row. open(_:) with a spot knows the sessions in a terminal too.
    @ObservationIgnored package var open: (String) -> Void
    // A right-click on a row: the row, the click point in the rows view, and the rows view. The
    // action runner shows the row menu there (ActionRunner.attach and RowMenu.show).
    @ObservationIgnored
    package var showRowMenu: (SessionRow, NSPoint, NSView) -> Void = { _, _, _ in }
    // The Bifrost menu of the window, for the three dots of Selected Item. The canvas sets it when
    // it gets the model.
    @ObservationIgnored package weak var menu: BifrostMenu?
    // The icon of the app that shows a row (SessionIconRules.holder), or nil. The shell gives
    // it at the init. The Watchlist reads it during its observation, so a new closure, a new icon
    // or a new app of a row shows at once.
    package var appIcon: (SessionRow) -> AppIcon?
    // The New session starts that run, in their order (SessionStarter.starting). The action runner
    // gives it when it links to the Overviews. The lists read it during their observation.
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
    package var pulls: PullsWaiting? {
        didSet {
            // Dismissed stays dismissed while they get fewer, and a new one shows again.
            guard let dismissedPulls, let pulls else { return }
            self.dismissedPulls = pulls.hasNews(since: dismissedPulls) ? nil : pulls
        }
    }
    @ObservationIgnored package var openPulls: () -> Void = {}
    private var dismissedPulls: PullsWaiting?

    // Counts what somebody did in the list: a key, a click that dismisses or folds. A list under
    // the pointer keeps its rows where they are until this goes up.
    package private(set) var settled = 0

    // Something that's selected and isn't a row.
    private var chosen: OverviewSpot?
    // The row of the last single click. A selection by anything else clears it.
    @ObservationIgnored var clickedRow: String?
    // The last alert that was dealt with and the ones after it, as they were then. It can be gone
    // by the next press, and the keys go on from there.
    @ObservationIgnored private var trail: [OverviewSpot] = []
    // What Undo takes back, the newest last.
    private var undoable: [Marked] = []
    // What was just done or what there's none of, for a few seconds.
    private let notice: TimedLine
    // True while the notice is about something that Undo takes back.
    private var noticeUndoes = false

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
        notice = TimedLine(time: .seconds(7), clock: clock)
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

    // Change the config of the Overview panel and save the result. A change with no effect writes
    // nothing. Only an Overview panel has a config.
    package func edit(_ panel: PanelID, _ change: (inout OverviewConfig) -> Void) {
        store.change { $0.updateOverview(panel, change) }
    }

    // MARK: - The list

    package func list(_ panel: PanelID) -> OverviewList { list(folded: config(panel).folded) }

    private func list(folded: Set<SessionGroup> = []) -> OverviewList {
        OverviewList(
            rows: sessions.rows.byName, starting: starting(), pulls: pulls,
            arePullsDismissed: arePullsDismissed, folded: folded)
    }

    package var arePullsDismissed: Bool { dismissedPulls != nil }

    // How many sessions and starts can't go on without the user, for the dot of the Overview
    // button and the number on the Dock icon. They're the ones under Needs attention, without the
    // pull requests.
    package var blocked: Int {
        list().sections.first { $0.group == .attention }?.spots.count { $0 != .pulls } ?? 0
    }

    // Somebody did something, so a list under the pointer shows what's there now.
    package func settle() { settled += 1 }

    // Left folds the group of what's selected.
    package func fold(_ panel: PanelID) {
        let list = list(panel)
        guard let spot = selectedSpot, list.spots.contains(spot), let group = list.group(of: spot)
        else { return }
        setFolded(true, group, in: panel)
    }

    // Right opens the group whose heading is selected.
    package func unfold(_ panel: PanelID) {
        if case .group(let group)? = selectedSpot { setFolded(false, group, in: panel) }
    }

    package func toggleFold(_ panel: PanelID, _ group: SessionGroup) {
        setFolded(!config(panel).folded.contains(group), group, in: panel)
    }

    // The selection goes to the heading when its row gets hidden, and back to the first row.
    private func setFolded(_ isFolded: Bool, _ group: SessionGroup, in panel: PanelID) {
        settle()
        let old = selectedSpot
        edit(panel) {
            if isFolded { $0.folded.insert(group) } else { $0.folded.remove(group) }
        }
        let list = list(panel)
        if isFolded, let old, old.session != nil || old == .pulls, list.group(of: old) == group {
            choose(.group(group))
        } else if !isFolded, old == .group(group), let first = list.first(in: group) {
            choose(first)
        }
    }

    // MARK: - The selection

    // What's selected: a session, or something else in the list. That goes with what it stands
    // for, and another selection of a session wins from it.
    package var selectedSpot: OverviewSpot? {
        if let chosen, chosen.session == selection.selectedId, isThere(chosen) { return chosen }
        return selection.selectedId.map(OverviewSpot.row)
    }

    private func isThere(_ spot: OverviewSpot) -> Bool {
        switch spot {
        case .group(let group): list().sections.contains { $0.group == group }
        case .trust, .start, .row, .pulls: list().group(of: spot) != nil
        }
    }

    package func select(_ spot: OverviewSpot) {
        notice.clear()
        clickedRow = nil
        choose(spot)
    }

    private func choose(_ spot: OverviewSpot?) {
        if case .row = spot { chosen = nil } else { chosen = spot }
        selection.selectedId = spot?.session
    }

    // What the arrow keys go through.
    package func spots(_ panel: PanelID) -> [OverviewSpot] { list(panel).spots }

    // Open what the row is about: the trust panel, the pull requests, the group or the session.
    package func open(_ spot: OverviewSpot, in panel: PanelID? = nil) {
        settle()
        switch spot {
        case .group(let group): if let panel { setFolded(false, group, in: panel) }
        case .trust: layout.apply(.open(.trust))
        case .pulls: openPulls()
        case .start: break
        case .row(let session):
            let row = sessions.rows.first { $0.sessionId == session }
            if row?.kind == .external { openTerminal(session) } else { open(session) }
        }
    }

    private var selectedRow: SessionRow? {
        sessions.rows.first { $0.sessionId == selection.selectedId }
    }

    // True when the Overview shows what's selected, in its list or in its details.
    package func showsSelection(_ panel: PanelID) -> Bool {
        guard let spot = selectedSpot else { return false }
        return detailsInView == panel || spots(panel).contains(spot)
    }

    // MARK: - Dismissing and reading

    // The key for it: dismiss or read what's selected, or restore it.
    package func dismiss(in panel: PanelID?) {
        switch selectedSpot {
        case .group, nil: break
        case .trust, .start, .row, .pulls:
            // Mark as unread is only in the menus, so a second D doesn't undo the first.
            guard let spot = selectedSpot, let action = attentionAction(spot),
                action != .markUnread
            else { return }
            mark(spot, in: panel)
        }
    }

    // What the user can do about something that asks for them: Dismiss, Restore, Mark as read or
    // Mark as unread. nil when there's nothing to do, as with a folder to trust.
    package func attentionAction(_ spot: OverviewSpot) -> ActionID? {
        switch spot {
        case .row(let id): sessions.rows.first { $0.sessionId == id }?.attentionAction
        case .pulls: arePullsDismissed ? .restore : .dismiss
        case .group, .trust, .start: nil
        }
    }

    // "Dismiss D", for the tooltip of a button.
    package func tip(_ action: ActionID) -> String {
        [action.label, action == .markUnread ? nil : shownKey(.dismiss)].compactMap(\.self)
            .joined(separator: "  ")
    }

    // Do it from the list. When it was selected, what's next in its group is selected after it, so
    // the same key goes on with that.
    package func mark(_ spot: OverviewSpot, in panel: PanelID?) {
        guard let action = attentionAction(spot) else { return }
        let next = panel.flatMap { list($0).neighbour(of: spot) }
        let wasSelected = selectedSpot == spot
        let isDone =
            switch spot {
            case .pulls: markPulls(action)
            case .row(let id): mark(action, [id])
            case .group, .trust, .start: false
            }
        guard isDone, wasSelected, let panel else { return }
        if let next { choose(next) } else if !spots(panel).contains(spot) { choose(nil) }
    }

    package func markAllRead() {
        mark(.markRead, sessions.rows.filter { $0.group == .newResponse }.map(\.sessionId))
    }

    package var dismissedCount: Int {
        list().sections.first { $0.group == .dismissed }?.spots.count ?? 0
    }

    package func restoreAll() {
        if arePullsDismissed { _ = markPulls(.restore) }
        mark(.restore, sessions.rows.filter(\.isDismissed).map(\.sessionId))
    }

    // Dismiss sessions, restore them, or mark them as read or unread: the × and the menu of a row,
    // D, and Selected Item. A session that has gone on since stays as it is. False when there was
    // nothing to do.
    @discardableResult
    package func mark(_ action: ActionID, _ ids: [String]) -> Bool {
        ids.first.map { remember(.row($0)) }
        let marked = sessions.rows.filter { ids.contains($0.sessionId) && apply(action, to: $0) }
        guard !marked.isEmpty else { return false }
        did(Marked(action: action, what: .sessions(marked)), as: action)
        return true
    }

    private func markPulls(_ action: ActionID) -> Bool {
        let old = pulls
        guard let old, old.text != nil, (action == .restore) == arePullsDismissed else {
            return false
        }
        remember(.pulls)
        dismissedPulls = action == .dismiss ? old : nil
        did(Marked(action: action, what: .pulls(old)), as: action)
        return true
    }

    private func did(_ marked: Marked, as action: ActionID) {
        undoable.append(marked)
        say(action, marked.what)
        noticeUndoes = true
        settle()
    }

    package var canUndo: Bool { !undoable.isEmpty }

    // Take back the last of these that can still be taken back.
    package func undoMark() {
        while let last = undoable.popLast() {
            guard let back = Self.opposite(last.action), let done = undo(last, with: back) else {
                continue
            }
            settle()
            say(back, done)
            return
        }
    }

    // What was taken back, or nil when all of it has gone on since.
    private func undo(_ last: Marked, with back: ActionID) -> Marked.What? {
        switch last.what {
        case .pulls(let old):
            // Not when one has come that nobody dismissed.
            guard let pulls, pulls.text != nil, (back == .restore) == arePullsDismissed,
                back == .restore || !pulls.hasNews(since: old)
            else { return nil }
            dismissedPulls = back == .dismiss ? pulls : nil
            return .pulls(pulls)
        case .sessions(let old):
            let rows = sessions.rows.filter { row in
                guard let old = old.first(where: { $0.sessionId == row.sessionId }) else {
                    return false
                }
                // Not something newer that nobody has dismissed or read.
                switch back {
                case .markUnread: if row.readSince != old.alert.since { return false }
                case .dismiss: if row.alert != old.alert { return false }
                default: break
                }
                return apply(back, to: row)
            }
            return rows.isEmpty ? nil : .sessions(rows)
        }
    }

    private struct Marked {
        enum What {
            // As they were before it.
            case sessions([SessionRow])
            case pulls(PullsWaiting)
        }

        var action: ActionID
        var what: What
    }

    private func apply(_ action: ActionID, to row: SessionRow) -> Bool {
        guard row.attentionAction == action else { return false }
        return switch action {
        case .dismiss: sessions.dismiss(row.sessionId)
        case .restore: sessions.restore(row.sessionId)
        case .markRead: sessions.markSeen(row.sessionId)
        case .markUnread: sessions.markUnread(row.sessionId)
        default: false
        }
    }

    private static func opposite(_ action: ActionID) -> ActionID? {
        switch action {
        case .dismiss: .restore
        case .restore: .dismiss
        case .markRead: .markUnread
        case .markUnread: .markRead
        default: nil
        }
    }

    private func say(_ action: ActionID, _ what: Marked.What) {
        let name =
            switch what {
            case .pulls: "pull requests"
            case .sessions(let rows) where rows.count == 1: withoutHiddenCharacters(rows[0].name)
            case .sessions(let rows): "\(rows.count)"
            }
        let text =
            switch action {
            case .restore: "Restored \(name)"
            case .markRead: "Marked \(name) as read"
            case .markUnread: "Marked \(name) as unread"
            default: "Dismissed \(name)"
            }
        show(text)
    }

    // Somebody looked at the session, so its response isn't new any more.
    package func look(_ session: String) {
        guard let row = sessions.rows.first(where: { $0.sessionId == session }),
            row.alert.goesWithALook
        else { return }
        remember(.row(session))
        _ = sessions.markSeen(session)
    }

    // MARK: - The next alert

    package static let noAlerts = "No alerts"

    private func remember(_ spot: OverviewSpot) {
        let alerts = list().alerts
        if let place = alerts.firstIndex(of: spot) { trail = Array(alerts[place...]) }
    }

    // The alert after the one that's selected, out of those that fit. The selected session often
    // has none any more, as the user has just dealt with it, so then it goes on from there. From
    // anywhere else it starts at the top, and after the last one too.
    private func alertAfterSelected(
        where fits: (OverviewSpot) -> Bool = { _ in true }
    ) -> OverviewSpot? {
        let alerts = list().alerts
        let fitting = alerts.filter(fits)
        guard let selected = selectedSpot else { return fitting.first }
        let order = trail.first == selected && !alerts.contains(selected) ? trail : alerts
        guard let place = order.firstIndex(of: selected) else { return fitting.first }
        return order[(place + 1)...].first(where: fitting.contains) ?? fitting.first
    }

    // Select the next alert that has a chat or a terminal to go to, for the caller to open. The
    // pull requests aren't one of them. nil when there's none.
    package func nextAlertToOpen() -> OverviewSpot? {
        let next = alertAfterSelected { spot in
            guard let id = spot.session else { return spot == .trust }
            return sessions.rows.first { $0.sessionId == id }?.canOpen == true
        }
        guard let next else {
            show(Self.noAlerts)
            return nil
        }
        go(to: next)
        return next
    }

    // Select the next thing that needs the user, and open its group when it's folded.
    package func selectNextAlert(_ panel: PanelID?) {
        guard let next = alertAfterSelected() else { return show(Self.noAlerts) }
        guard next != selectedSpot else { return show("No other alerts") }
        go(to: next)
        guard let panel, let group = list().group(of: next),
            config(panel).folded.contains(group)
        else { return }
        edit(panel) { $0.folded.remove(group) }
    }

    // True when Next alert has somewhere else to go.
    package var hasOtherAlert: Bool { list().alerts.contains { $0 != selectedSpot } }

    private func go(to alert: OverviewSpot) {
        remember(alert)
        select(alert)
    }

    // MARK: - The line at the bottom

    private func show(_ text: String) {
        noticeUndoes = false
        notice.show(text, id: 0, untilHidden: false)
    }

    // The text that takes the place of the keys at the bottom for a while, or nil.
    package var noticeText: String? { notice.text }
    // True when Undo takes back what it says.
    package var noticeHasUndo: Bool { notice.text != nil && noticeUndoes && canUndo }

    // What the keys at the bottom are about.
    package func hintSubject(_ panel: PanelID) -> KeyHints.Subject {
        guard showsSelection(panel), let spot = selectedSpot else {
            return list(panel).sections.isEmpty && sessions.loaded ? .empty : .none
        }
        switch spot {
        case .trust, .pulls: return .line(open: "Open", mark: attentionAction(spot))
        case .group: return .heading
        case .start: return .none
        case .row(let session):
            guard let row = sessions.rows.first(where: { $0.sessionId == session }) else {
                return .none
            }
            let canMessage =
                row.isOwnedAndNotParked && row.shortId != nil && !row.alert.blocksPrompt
            return .line(
                open: row.canOpen ? row.openLabel : nil, mark: attentionAction(spot),
                canInterrupt: row.isOwnedAndNotParked && row.state == .working,
                canMessage: canMessage,
                canResume: row.state == .parked && row.group == .parked)
        }
    }

    // MARK: - The rows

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

    // The wall time of now in milliseconds since 1970, the time form of a row.
    package var nowMilliseconds: Int { now().millisecondsSince1970 }
}
