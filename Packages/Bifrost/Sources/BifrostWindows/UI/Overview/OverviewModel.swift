// The model of the Overview panels (docs/behaviour/overview.md): what each remembers, the tiles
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
import BifrostLook
import BifrostSessions
import Foundation
import Observation

// What the card is about, and the Overview that shows it.
package struct OverviewCard: Equatable, Sendable {
    package enum Subject: Hashable, Sendable {
        case spot(OverviewSpot)
        // Everything behind a folder tab.
        case list(OverviewTarget)
    }

    package var subject: Subject
    package var panel: PanelID

    package var spot: OverviewSpot? { if case .spot(let spot) = subject { spot } else { nil } }
    package var list: OverviewTarget? {
        if case .list(let target) = subject { target } else { nil }
    }
}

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
    // The canvas, for a session that's dragged out of the tiles. It sets this itself too.
    @ObservationIgnored weak var canvas: CanvasView?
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
    // (OverviewDetails). It comes with the action runner, and until then they never show.
    package var selectedItem: () -> SelectedItemPanels? = { nil }
    // Go into the list of what a session runs, or back to the rows. The same part sets it.
    @ObservationIgnored package var showAgents: (_ sessionId: String) -> Void = { _ in }
    // Go to the terminal of a session that runs outside Bifrost. The action runner gives it.
    @ObservationIgnored package var openTerminal: (String) -> Void = { _ in }
    // The keys of now, for the card and the tooltips. The app sets them at each change.
    package var keys = KeyMap.defaults
    // Run the command of a key, for a button that does the same. The key commands give it.
    @ObservationIgnored package var run: (KeySlot) -> Void = { _ in }
    // Live tiles or folder tabs. The app sets it at each change of the settings.
    package var overviewLook = OverviewLook()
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

    // Counts what somebody did in the tiles, such as a click that dismisses. Tiles that stay still
    // for the pointer or a card show once what's there now when this goes up.
    package private(set) var settled = 0

    // Something that's selected and isn't a session.
    private var chosen: OverviewSpot?
    // The card somebody opened. card says whether it still shows.
    private var opened: OverviewCard?
    // Whether that was about something that needs attention. Once it's answered the card is done.
    private var openedAsks = false
    // The field in the card and the session it's there for, while it shows.
    var cardField: (session: String, box: SendBoxView)?
    // Called when somebody selects something, or opens or closes a card, so that all of it is drawn
    // in the same frame. What changes by itself is seen a turn of the run loop later.
    @ObservationIgnored var onChoice: () -> Void = {}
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

    // MARK: - The tiles

    package var tiles: OverviewTiles {
        OverviewTiles(
            rows: sessions.rows.byName, starting: starting(), pulls: pulls,
            arePullsDismissed: arePullsDismissed)
    }

    package var arePullsDismissed: Bool { dismissedPulls != nil }

    // How many sessions and starts can't go on without the user, for the dot of the Overview
    // button and the number on the Dock icon. A session that failed isn't one of them.
    package var blocked: Int {
        let starts = StartingSession.shown(starting(), rows: sessions.rows)
        return sessions.rows.count { $0.group == .attention }
            + starts.count { $0.refused != nil }
    }

    // Somebody did something, so tiles under the pointer show what's there now.
    package func settle() { settled += 1 }

    // MARK: - The selection

    // What's selected: a session, or something else in the tiles. That goes with what it stands
    // for, and another selection of a session wins from it.
    package var selectedSpot: OverviewSpot? {
        if let chosen, chosen.session == selection.selectedId, tiles.kind(of: chosen) != nil {
            return chosen
        }
        return selection.selectedId.map(OverviewSpot.row)
    }

    package func select(_ spot: OverviewSpot) {
        notice.clear()
        clickedRow = nil
        choose(spot)
    }

    // An open card goes along.
    private func choose(_ spot: OverviewSpot?) {
        if case .row = spot { chosen = nil } else { chosen = spot }
        selection.selectedId = spot?.session
        if let opened { showCard(of: spot, in: opened.panel) }
        onChoice()
    }

    // Open what the row is about: the trust panel, the pull requests or the session.
    package func open(_ spot: OverviewSpot) {
        settle()
        closeCard()
        switch spot {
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

    // What a row says now, or nil for one that isn't there.
    package func line(_ spot: OverviewSpot) -> OverviewLine? {
        OverviewLine(
            spot, row: { id in sessions.rows.first { $0.sessionId == id } }, starting: starting(),
            pulls: pulls, arePullsDismissed: arePullsDismissed, now: nowMilliseconds)
    }

    // What a session says now, or nil while the list doesn't have it.
    func line(of sessionId: String) -> OverviewLine? {
        sessions.rows.first { $0.sessionId == sessionId }
            .map { OverviewLine($0, now: nowMilliseconds) }
    }

    // The menu of its row, somewhere else than on the row.
    func showMenu(of sessionId: String, at point: NSPoint, in view: NSView) {
        guard let row = sessions.rows.first(where: { $0.sessionId == sessionId }) else { return }
        closeCard()
        showRowMenu(row, point, view)
    }

    // The panel that a row can become when it's dragged: only a session of ours that runs has one.
    func chat(of row: SessionRow?) -> PanelID? {
        guard let row, row.isOwnedAndNotParked else { return nil }
        return SessionID(row.sessionId).map(PanelID.chat)
    }

    // MARK: - The card

    // The card that shows, or nil. One of a session goes with the selection, and Fixed has no
    // Overview.
    package var card: OverviewCard? {
        guard let opened, layout.router == nil else { return nil }
        switch opened.subject {
        case .spot(let spot):
            guard spot == selectedSpot, let kind = tiles.kind(of: spot) else { return nil }
            let isDone = openedAsks && kind != .attention
            return !isDone || spot.session.map(keepsField) == true ? opened : nil
        case .list(.problem): return overviewLook.style == .tabs && problem != nil ? opened : nil
        case .list(.heading(let kind)), .list(.more(let kind)), .list(.all(let kind)):
            return overviewLook.style == .tabs && tiles[kind] != nil ? opened : nil
        case .list(.spot): return nil
        }
    }

    // While somebody writes in the card's field, or has something there that they haven't sent, the
    // card stays with it, also when the session goes on by itself.
    func keepsField(of session: String) -> Bool {
        guard let cardField, cardField.session == session else { return false }
        let box = cardField.box
        return !box.model.isSending(session)
            && (box.look.isWriting || !box.model.draft(session).isEmpty)
    }

    // The field never goes while the keyboard is in it, not even once the message is on its way.
    func showsField(of session: String) -> Bool {
        guard let cardField, cardField.session == session else { return false }
        return cardField.box.look.hasKeys || keepsField(of: session)
    }

    func hasCard(_ session: String) -> Bool { card?.spot == .row(session) }

    // True until somebody closes the card, also when it has gone by itself.
    var isCardOpen: Bool { opened != nil }

    // The card with everything behind a folder tab.
    package func showList(_ target: OverviewTarget, in panel: PanelID) {
        opened = OverviewCard(subject: .list(target), panel: panel)
        openedAsks = false
        onChoice()
    }

    // Show what's selected in the card of the Overview.
    package func showCard(in panel: PanelID) {
        guard let spot = selectedSpot else { return }
        showCard(of: spot, in: panel)
        onChoice()
    }

    private func showCard(of spot: OverviewSpot?, in panel: PanelID) {
        let kind = spot.flatMap(tiles.kind(of:))
        opened = kind == nil ? nil : spot.map { OverviewCard(subject: .spot($0), panel: panel) }
        openedAsks = kind == .attention
    }

    package func closeCard() {
        guard opened != nil else { return }
        opened = nil
        onChoice()
    }

    // MARK: - Dismissing and reading

    // The key for it: dismiss or read what's selected, or restore it.
    package func dismissSelected() {
        // Mark as unread is only in the menus, so a second D doesn't undo the first.
        guard let spot = selectedSpot, let action = attentionAction(spot), action != .markUnread
        else { return }
        mark(spot)
    }

    // What the user can do about something that asks for them: Dismiss, Restore, Mark as read or
    // Mark as unread. nil when there's nothing to do, as with a folder to trust.
    package func attentionAction(_ spot: OverviewSpot) -> ActionID? {
        switch spot {
        case .row(let id): sessions.rows.first { $0.sessionId == id }?.attentionAction
        case .pulls: arePullsDismissed ? .restore : .dismiss
        case .trust, .start: nil
        }
    }

    // "Dismiss D", for the tooltip of a button.
    package func tip(_ action: ActionID) -> String {
        [action.label, action == .markUnread ? nil : shownKey(.dismiss)].compactMap(\.self)
            .joined(separator: "  ")
    }

    // Do it from the tiles. When it was selected, what's next in its tile is selected after it, so
    // the same key goes on with that. An open card goes to the next one that needs attention, and
    // closes after anything else.
    package func mark(_ spot: OverviewSpot) {
        guard let action = attentionAction(spot) else { return }
        let next = tiles.neighbour(of: spot)
        let wasSelected = selectedSpot == spot
        let stays = tiles.kind(of: spot) == .attention
        let isDone =
            switch spot {
            case .pulls: markPulls(action)
            case .row(let id): mark(action, [id])
            case .trust, .start: false
            }
        guard isDone, wasSelected else { return }
        if !stays { closeCard() }
        choose(next)
    }

    // The new responses that a list shows. One that came in while the list stayed still isn't one
    // of them, as nobody has seen it there.
    package func markAllRead(_ shown: [OverviewSpot]) {
        mark(.markRead, shown.compactMap(\.session))
    }

    package var dismissedCount: Int {
        tiles[.dismissed]?.count ?? 0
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
        guard let old, old.count > 0, (action == .restore) == arePullsDismissed else {
            return false
        }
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
            guard let pulls, pulls.count > 0, (back == .restore) == arePullsDismissed,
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
        let alerts = tiles.alerts
        if let place = alerts.firstIndex(of: spot) { trail = Array(alerts[place...]) }
    }

    // The alert after the one that's selected, out of those that fit. The selected session often
    // has none any more, as the user has just dealt with it, so then it goes on from there. From
    // anywhere else it starts at the top, and after the last one too.
    private func alertAfterSelected(
        where fits: (OverviewSpot) -> Bool = { _ in true }
    ) -> OverviewSpot? {
        let alerts = tiles.alerts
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

    // Select the next thing that needs the user.
    package func selectNextAlert() {
        guard let next = alertAfterSelected() else { return show(Self.noAlerts) }
        if next == selectedSpot, card != nil { return show("No other alerts") }
        go(to: next)
    }

    private func go(to alert: OverviewSpot) {
        remember(alert)
        select(alert)
    }

    // MARK: - The notice

    private func show(_ text: String) {
        noticeUndoes = false
        notice.show(text, id: 0, untilHidden: false)
    }

    // What shows at the bottom for a few seconds, or nil.
    package var noticeText: String? { notice.text }
    // True when Undo takes back what it says.
    package var noticeHasUndo: Bool { notice.text != nil && noticeUndoes && canUndo }

    // MARK: - The rows

    // The notice and the error of the actions while no frame shows the Selected Item panel or the
    // details of an Overview, which is where they usually show, so neither is ever out of sight or
    // there twice.
    package var unseenActionNotice: String? { showsActions ? actionNotice() : nil }
    package var unseenActionError: String? { showsActions ? actionError() : nil }

    // What went wrong with the session list or with an action, or a notice of one. The notice is
    // here and not in the note, as it can be long, and one about a Delete or a Hand over stays for
    // minutes.
    package var problem: OverviewProblem? {
        let list: String? =
            switch sessions.status {
            case .failed: OverviewProblem.failed(updatedAt: sessions.updatedAt)
            case .claudeNotFound: AgentListError.claudeNotFound.message
            case .starting, .ready: nil
            }
        let error = unseenActionError
        let lines = [list, unseenActionNotice, error].compactMap(\.self)
        guard !lines.isEmpty else { return nil }
        return OverviewProblem(
            text: lines.joined(separator: "\n"), isError: list != nil || error != nil,
            closes: error != nil)
    }

    // No panel in view shows them already.
    private var showsActions: Bool {
        let frame = layout.layout.frame(of: .selectedItem)
        return (frame == nil || frame?.active != .selectedItem || frame?.minimised == true)
            && detailsInView == nil
    }

    // The sessions whose chat is open, also in a tab that isn't active.
    package var openChats: Set<SessionID> {
        var sessions = Set<SessionID>()
        for case .chat(let session) in layout.layout.openPanels { sessions.insert(session) }
        return sessions
    }

    // The wall time of now in milliseconds since 1970, the time form of a row.
    package var nowMilliseconds: Int { now().millisecondsSince1970 }
}
