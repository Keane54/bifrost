import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostSessions

// The commands of the Bifrost keys. The window key filter gives each slot that acts.
//
// Each slot has its command here: the window commands, the Overview commands, the row commands,
// the session keys, the Settings key (settings:mod, Cmd+,) and the keys of the Event log, the
// Usage HUD and the review window. Esc and the dictation key have their own paths: the key layer
// gives Esc as an intent (escape(_:in:)), and the chat input reads the dictation key.
// docs/behaviour/keys.md lists the slots.
//
// The session keys run their action through the action runner (runner): on the selected row, on
// the clicked row of a hold click, or with no row (New session and Resume all). A focus in a chat
// window selects the row of its chat, so a key in a chat acts on its session. The runner reads the
// row by its ID at the run, and it shows the reason of a refusal in its error line. While a dialog
// shows, no session key and no global key acts.
@MainActor
public final class KeyCommands {
    private let layout: WindowLayoutModel
    private let sideBar: SideBarModel
    private let selection: SelectionModel
    // The Overview bodies and their model: the list and the rows focus of each Overview.
    private let overviews: OverviewPanels
    private let openChat: (String) -> Void
    private let menu: (MenuItemModel.Action) -> Void
    // The runner of the session actions. The app sets it when the services found claude. With
    // no runner, the session keys and the global keys do nothing.
    package var runner: ActionRunner?
    // The sessions column of the Fixed layout, whose lines the keys that pick a row count there.
    package var fixedSessions: FixedSessionsModel?

    // openChat opens the chat of a session ID, or brings its frame to the front. menu runs an
    // action of the menu (the keys of toggle-fullscreen and of the review window).
    package init(
        layout: WindowLayoutModel, sideBar: SideBarModel, selection: SelectionModel,
        overviews: OverviewPanels, openChat: @escaping (String) -> Void,
        menu: @escaping (MenuItemModel.Action) -> Void
    ) {
        self.layout = layout
        self.sideBar = sideBar
        self.selection = selection
        self.overviews = overviews
        self.openChat = openChat
        self.menu = menu
        overviews.model.run = { [weak self] in self?.run($0) }
    }

    // The command of a key slot. Esc and the dictation key do nothing here (see the header).
    package func run(_ slot: KeySlot) {
        // While another view owns the window (Fixed), the Overviews, stacks and named layouts are
        // hidden, so their keys do nothing (focusRows would focus a hidden view). Only the keys
        // that pick a row, and the one that opens the next alert, have rows there too, in the
        // sessions column.
        if layout.router != nil, Self.actsOnPanels(slot.command) {
            if case .selectRow(let row) = slot.command { pickInFixed(row) }
            if slot == .openNextAlert { openNextAlert() }
            return
        }
        // A button with the command of a key ends the hold of a list, as the key does.
        overviews.model.settle()
        switch slot.command {
        // The menu gets the keys of the two menu slots first. The debug test port can give them
        // here too.
        case .closePanel: layout.apply(.closeActive)
        case .toggleFullscreen: menu(.toggleFullScreen)
        case .prevStackTab: stepStack(by: -1)
        case .nextStackTab: stepStack(by: 1)
        case .loadLayout(let number): loadLayout(number)
        case .saveLayout: sideBar.openLayoutSave()
        case .focusOverview: focusOverview()
        case .toggleDetails: if let focused { overviews.model.toggleDetails(focused) }
        case .selectRow(let row): selectRow(row)
        case .selectPrev: stepRow(by: -1)
        case .selectNext: stepRow(by: 1)
        case .nextAlert where slot == .openNextAlert: openNextAlert()
        case .nextAlert: nextAlert()
        case .showAgents: showAgents()
        case .dismiss: overviews.model.dismissSelected()
        case .open: openSelected()
        case .openBeside: openSelected(beside: true)
        case .interrupt, .sendMessage, .runSlash, .rename, .showInfo, .copyId, .openProject,
            .openInTerminal, .takeControl, .resume, .setPriority, .stop, .delete:
            if let id = keySession { runSessionKey(slot.command, on: id) }
        case .newSession: runGlobal(.newSession)
        case .resumeAll: runGlobal(.resumeAll)
        // The dictation key does nothing here: the input of the chat reads the hold key.
        case .dictation: break
        // The panel keys open their panel, or bring it to the front.
        case .eventLog: layout.apply(.open(.eventLog))
        case .usageHud: layout.apply(.open(.usageHud))
        case .openReviewWindow: menu(.openReviewWindow)
        // The Settings key opens Settings, or brings it to the front.
        case .settings: openSettings()
        // The key layer gives Esc as an intent (escape(_:in:)).
        case .escape: break
        }
    }

    // The hold click of a hold slot on a row (planHold). The action acts on the clicked row, and
    // the click does not select the row (D8). Send message then selects the row for its send box,
    // as the button does. The hold slots are Open, Send message, Show Info, Open in terminal,
    // Interrupt and Set priority 1 to 5.
    package func runHold(_ slot: KeySlot, row: String) {
        switch slot.command {
        case .open: open(row)
        default: runSessionKey(slot.command, on: row)
        }
    }

    // The intent of Esc. In the send box, Esc gives up the focus of the send box: the window
    // becomes the first responder, so the focus is in the other zone and the draft stays. From the
    // box in a card it goes back to the rows, and the next Esc closes the card. Else Esc opens
    // Settings and brings it to the front, or closes it when it is the active panel of
    // the top frame.
    package func escape(_ intent: EscapeIntent, in window: NSWindow? = nil) {
        switch intent {
        case .none: break
        case .leaveSendBox:
            if let card = overviews.model.card {
                overviews.focusRows(card.panel)
            } else {
                _ = window?.makeFirstResponder(nil)
            }
        case .openSettings:
            if overviews.model.card != nil { overviews.model.closeCard() } else { openSettings() }
        case .closeSettings: layout.apply(.close(.settings))
        }
    }

    // True when Settings shows on top (the Esc rule), from the layout model, which knows when a
    // router owns the window.
    package var settingsOnTop: Bool { layout.settingsOnTop }

    // The keys that act only on the panel layout: the Overviews, their rows, the stacks and the
    // named layouts. Every command is listed, so a new one needs a decision here.
    static func actsOnPanels(_ command: KeyCommand) -> Bool {
        switch command {
        case .focusOverview, .selectRow, .selectPrev, .selectNext, .nextStackTab, .prevStackTab,
            .loadLayout, .saveLayout, .nextAlert, .showAgents, .dismiss, .toggleDetails:
            true
        case .newSession, .open, .openBeside, .sendMessage, .runSlash, .interrupt, .rename,
            .showInfo, .copyId, .openProject, .openInTerminal, .takeControl, .resume, .resumeAll,
            .setPriority, .closePanel, .stop, .delete, .eventLog, .usageHud, .openReviewWindow,
            .settings, .toggleFullscreen, .escape, .dictation:
            false
        }
    }

    // MARK: - The window commands

    private func openSettings() {
        layout.apply(.open(.settings))
    }

    // The tab after or before the one in front, in the top frame or among the sessions of its
    // Overview when that has any. It wraps.
    private func stepStack(by step: Int) {
        guard let frame = layout.layout.topFrame else { return }
        let sessions = layout.layout.inside[frame.active]
        let (tabs, front) =
            sessions?.front.map { (sessions?.tabs ?? [], $0) } ?? (frame.panels, frame.active)
        guard tabs.count > 1, let index = tabs.firstIndex(of: front) else { return }
        layout.apply(.activate(tabs[(index + step + tabs.count) % tabs.count]))
    }

    // load-layout.<n> loads the named layout at index n - 1.
    private func loadLayout(_ number: Int) {
        guard sideBar.layoutNames.indices.contains(number - 1) else { return }
        sideBar.loadLayout(sideBar.layoutNames[number - 1])
    }

    // MARK: - The Overview commands

    // The focused Overview: the Overview whose rows view is the first responder, else the active
    // Overview of the highest frame that shows. The row keys act on it. nil when no Overview shows
    // as the active panel of a frame.
    private var focused: PanelID? {
        overviews.focusedPanel ?? Self.focusedOverview(layout.layout.frames)
    }

    // The active Overview of the highest frame that shows and has an Overview as its active
    // panel.
    static func focusedOverview(_ frames: [LayoutFrame]) -> PanelID? {
        frames.last { !$0.minimised && $0.active.kind == .overview }?.active
    }

    // The focused Overview, else the top Overview of the side bar, else a new overview:1 (D9).
    // Then its rows view becomes the first responder, so the Bifrost keys act on its rows.
    private func focusOverview() {
        let panel = focused ?? SideBarModel.topOverview(layout.layout.frames) ?? .overview(1)
        layout.apply(.open(panel))
        overviews.focusRows(panel)
    }

    // MARK: - The row commands

    // select-row.<n> selects the n-th session of the tiles. With no Overview, the row keys do
    // nothing.
    private func selectRow(_ number: Int) {
        guard focused != nil else { return }
        let rows = overviews.model.tiles.spots.filter { $0.session != nil }
        if rows.indices.contains(number - 1) { overviews.model.select(rows[number - 1]) }
    }

    // In Fixed, select-row.<n> picks the n-th session of the column, as a click on it does.
    private func pickInFixed(_ number: Int) {
        guard let fixedSessions, fixedSessions.sessionIds.indices.contains(number - 1) else {
            return
        }
        fixedSessions.click(fixedSessions.sessionIds[number - 1])
    }

    // The next or the previous row, from one tile on to the next. A step past the first or the
    // last one does nothing. With no selection, the next one is the first and the previous one is
    // the last.
    private func stepRow(by step: Int) {
        guard focused != nil else { return }
        let model = overviews.model
        let spots = model.tiles.spots
        guard let first = spots.first, let last = spots.last else { return }
        guard let selected = model.selectedSpot, let index = spots.firstIndex(of: selected) else {
            model.select(step > 0 ? first : last)
            return
        }
        let next = index + step
        if spots.indices.contains(next) { model.select(spots[next]) }
    }

    // The next thing that needs the user, in a card, with the keyboard in the rows, so Return opens
    // it.
    private func nextAlert() {
        guard let panel = focused else { return }
        overviews.model.selectNextAlert()
        overviews.model.showCard(in: panel)
        overviews.focusRows(panel)
    }

    // The same from anywhere, and straight into the chat or the terminal of the session. In Fixed
    // that's a pick in the sessions column, which says so too when there's nothing to go to.
    private func openNextAlert() {
        guard runner?.dialogs.isOpen != true else { return }
        let alert = overviews.model.nextAlertToOpen()
        if alert == .trust { return overviews.model.open(.trust) }
        let next = alert?.session
        if layout.router == nil {
            if let next { open(next) }
        } else if let next {
            fixedSessions?.click(next)
        } else {
            runner?.messages.notify(OverviewModel.noAlerts)
        }
    }

    // Somebody pressed a key, so the lists don't have to stay still for a click any more.
    func typed() { overviews.letGo() }

    // The keyboard or a press went to the view. In Selected Item and in the details somebody goes
    // on from there, so the card doesn't stay in the way.
    func went(to view: NSView) {
        if SelectedItemPanel.around(view) != nil { overviews.model.closeCard() }
        overviews.model.canvas?.went(to: view)
    }

    // Somebody looked at the chat of the session.
    func look(_ session: String) { overviews.model.look(session) }

    // Into the list of what a session runs and what happened in it.
    private func showAgents() {
        let model = overviews.model
        if case .row(let session)? = model.selectedSpot { model.showAgents(session) }
    }

    // Open the chat of a row, or the terminal of one outside Bifrost. A parked row has neither.
    private func open(_ id: String) {
        overviews.model.closeCard()
        if selection.ownedIds.contains(id) { openChat(id) } else { overviews.model.open(.row(id)) }
    }

    // beside puts it beside the open sessions of the Overview, which only a session of ours has.
    private func openSelected(beside: Bool = false) {
        if let id = keySession {
            guard beside, selection.ownedIds.contains(id) else { return open(id) }
            overviews.model.closeCard()
            return runSessionKey(.openBeside, on: id)
        }
        if let spot = overviews.model.selectedSpot, spot.session == nil {
            overviews.model.open(spot)
        }
    }

    // MARK: - The session keys

    // The session that the session keys act on: the selected one, when it has a row.
    private var keySession: String? {
        guard selection.hasSelectedRow else { return nil }
        return overviews.model.selectedSpot?.session
    }

    // Run the action of a session key on the session of a row. The runner plans the action for
    // the row of now: an action that is off for the row plans none and does nothing. While a
    // dialog shows, no session key acts.
    private func runSessionKey(_ command: KeyCommand, on sessionId: String) {
        guard let runner, !runner.dialogs.isOpen,
            let action = Self.sessionAction(command, defaultApp: runner.defaultProjectApp)
        else { return }
        runner.run(action.id, sessionId, arg: action.arg)
    }

    // Run a global key. While a dialog shows, it does nothing.
    private func runGlobal(_ id: GlobalActionID) {
        guard let runner, !runner.dialogs.isOpen else { return }
        runner.runGlobal(id)
    }

    // The action of a session key on a row, and the choice that the key gives it. Set priority 0
    // gives no priority. Open project gives the default project app (defaultApp), and with no
    // default app it has no action. nil for a command that is no session action of a row.
    package static func sessionAction(
        _ command: KeyCommand, defaultApp: @autoclosure () -> ProjectAppID?
    ) -> KeyAction? {
        let id: ActionID
        switch command {
        case .openBeside: id = .openBeside
        case .sendMessage: id = .sendMessage
        case .runSlash: id = .runSlash
        case .interrupt: id = .interrupt
        case .rename: id = .rename
        case .showInfo: id = .showInfo
        case .copyId: id = .copyId
        case .openInTerminal: id = .openInTerminal
        case .takeControl: id = .takeControl
        case .resume: id = .resume
        case .stop: id = .stop
        case .delete: id = .delete
        case .setPriority(let number):
            return KeyAction(id: .setPriority, arg: .priority(SessionPriority(rawValue: number)))
        case .openProject:
            return defaultApp().map { KeyAction(id: .openProject, arg: .app($0)) }
        case .newSession, .selectRow, .selectPrev, .selectNext, .focusOverview, .open,
            .resumeAll, .closePanel, .prevStackTab, .nextStackTab, .toggleDetails,
            .loadLayout, .saveLayout, .eventLog, .usageHud, .openReviewWindow, .settings,
            .toggleFullscreen, .escape, .dictation, .nextAlert, .showAgents, .dismiss:
            return nil
        }
        return KeyAction(id: id, arg: nil)
    }
}

// A session action that a key runs on a row: the action, and the choice of a menu that the key
// gives it.
package struct KeyAction: Equatable {
    package let id: ActionID
    package let arg: MenuArg?
}
