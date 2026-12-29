// The action runner (docs/behaviour/actions.md, "The action runner"): it runs the plan of a
// session action (RunPlan) for the row of now. It asks with the confirm dialog first where the
// plan has a confirmation, runs the command of the action, and shows the result in the notice
// line or the error line. It also gives the context that the action model needs, and the steps
// that the dialogs and the row menu use.
//
// - Each run reads the row by its ID at the time of the run, so a menu or a button that shows an
//   old row never acts on it. An action that is off for the row of now plans none and does
//   nothing.
// - The running set holds each session with a call that did not end. The session commands also
//   lock a session (SessionActions.isRunning), and the context counts both.
// - What the actions say is in messages (ActionMessages): the notices, the errors and the sends
//   that failed.
// - Hand over runs the hand-over of the shell (HandOver) while the session counts as running.
//   After a good hand-over, the chat of the old session shows the new session, the new row is
//   selected, and the old session parks after a check of its real state (HandOver.checkPark).
// - Only the quit of the app stops a command that runs (SessionActions.stop). The UI never cancels
//   one.
// - A new session starts in starter (SessionStarter), for New session, Hand over and a module.
// - The runner owns each task of its runs. A task leaves the list at its end, and stop() at the
//   quit cancels the tasks that did not end.
import BifrostChat
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostSettings
import Foundation
import Observation

// A step of the Take control loader of a chat. start: the call starts. stop: the call failed.
// finish: the call worked, and the loader waits for the first output of the chat.
package enum LoaderStep: Sendable, Equatable {
    case start, stop, finish
}

@MainActor
@Observable
package final class ActionRunner {
    // The notice while the check for unmerged work of a Delete runs.
    package static let checkingNotice = "Checking for unmerged work..."
    // The end of the Delete text of a session with an unsent message.
    package static let unsentGoes = "\n\nThe unsent message is deleted too."
    // The notice while a hand-over waits for its note. The wait can take some minutes.
    package static let handOverNotice = "Writing the hand-over note..."
    // The start of the error when the old session does not park after a good hand-over.
    package static let parkFailedNotice =
        "The new session started, but Bifrost couldn't park the old one."

    @ObservationIgnored private let actions: SessionActions
    @ObservationIgnored private let input: SessionInput
    @ObservationIgnored private let registry: RegistryService
    @ObservationIgnored private let apps: AppActions
    @ObservationIgnored private let terminals: TerminalLauncher
    @ObservationIgnored private let layout: WindowLayoutModel
    @ObservationIgnored package let selection: SelectionModel
    @ObservationIgnored private let chats: ChatTerminals?
    @ObservationIgnored package let dialogs: DialogHost
    @ObservationIgnored private let uiState: UIStateStore
    // The drafts of the send boxes and the prompt of New session.
    @ObservationIgnored package let unsent: UnsentTextStore
    @ObservationIgnored private let settings: () -> Settings
    @ObservationIgnored private let installedApps: () -> [InstalledApp]
    // nil: Hand over does nothing.
    @ObservationIgnored private let handOver: HandOver?

    // The notice line, the error line and the failed sends.
    @ObservationIgnored package let messages: ActionMessages
    // The starts of new sessions.
    @ObservationIgnored package let starter: SessionStarter
    // Who may have the keyboard when something ends late. The shell gives it the window.
    @ObservationIgnored package let keyboard = KeyboardHold()
    // The sessions with a call of this runner that did not end.
    private var running: Set<String> = []
    // The commands of the menus that are on their way, each with its session, so a second click
    // doesn't run one twice.
    @ObservationIgnored private var sending: Set<String> = []
    // True from a click on Resume all until its end, so a second click does nothing.
    private var resumingAll = false

    // Focus the send box of the Selected Item panel for the session, after Send message (false)
    // or Run slash command (true) opened the panel. The Selected Item part sets it when it makes
    // its model (SelectedItemPanels). The panel opens at once, so the send box of the session
    // shows when the call comes.
    @ObservationIgnored package var focusSendBox: (_ sessionId: String, _ slash: Bool) -> Void = {
        _, _ in
    }
    // The session showed in its terminal, which is a look at it. attach sets it.
    @ObservationIgnored private var look: (String) -> Void = { _ in }
    // Dismiss a session or mark it as read, or take that back. attach sets it.
    @ObservationIgnored private var mark: (ActionID, String) -> Void = { _, _ in }
    // True while the details of an Overview show the selected session. The Selected Item part sets
    // it too.
    @ObservationIgnored package var detailsInView: () -> Bool = { false }
    // The steps of the Take control loader of each chat. With the chats, the init gives each
    // step to them, and the chat body shows the loader. A test can record the steps here.
    @ObservationIgnored package var loader: (String, LoaderStep) -> Void = { _, _ in }
    // The tasks of the runs and of the starts that did not end.
    @ObservationIgnored private let tasks = RunTasks()
    #if DEBUG
    // The task of the last run that does its work later (a send, a call or Resume all). A test
    // and the debug test port wait for it.
    package var lastTask: Task<Void, Never>? { tasks.last }
    #endif

    // settings gives the settings of now, and installedApps the installed apps of Open project
    // (ProjectApps.projectApps). The runner reads them at each run on the main actor, so the app
    // gives a list that it found off the main actor, not a new search of the files. The lines
    // use the clock. handOver is the hand-over that the Hand over action runs. With no unsent, the
    // unsent text is kept in memory only.
    package init(
        actions: SessionActions, input: SessionInput, registry: RegistryService,
        apps: AppActions, terminals: TerminalLauncher, layout: WindowLayoutModel,
        selection: SelectionModel, chats: ChatTerminals?, dialogs: DialogHost,
        uiState: UIStateStore, settings: @escaping () -> Settings,
        installedApps: @escaping () -> [InstalledApp], clock: any Clock<Duration>,
        handOver: HandOver? = nil, unsent: UnsentTextStore? = nil
    ) {
        self.actions = actions
        self.input = input
        self.registry = registry
        self.apps = apps
        self.terminals = terminals
        self.layout = layout
        self.selection = selection
        self.chats = chats
        self.dialogs = dialogs
        self.uiState = uiState
        self.settings = settings
        self.installedApps = installedApps
        self.handOver = handOver
        self.unsent = unsent ?? UnsentTextStore()
        messages = ActionMessages(
            clock: clock, unsent: self.unsent, layout: layout, keyboard: keyboard,
            name: { id in registry.rows.first { $0.sessionId == id }?.name },
            isCheckingSessions: { actions.isCheckingSessions })
        starter = SessionStarter(
            actions: actions, layout: layout, selection: selection, uiState: uiState,
            unsent: self.unsent, messages: messages, tasks: tasks, keyboard: keyboard)
        if let chats {
            loader = { [weak chats] sessionId, step in
                switch step {
                case .start: chats?.startLoader(sessionId)
                case .stop: chats?.stopLoader(sessionId)
                case .finish: chats?.finishLoader(sessionId)
                }
            }
        }
    }

    // MARK: - The context

    // The row of the session now, or nil.
    package func row(_ sessionId: String) -> SessionRow? {
        registry.rows.first { $0.sessionId == sessionId }
    }

    // The history of the dialogs and of the slash commands.
    package var history: History { uiState.state.dialogHistory }

    package func context(_ sessionId: String) -> ActionContext {
        let rows = registry.rows
        let row = rows.first { $0.sessionId == sessionId }
        let settings = settings()
        // The Delete of a row with a short ID and a sharer keeps the folder (folderSharer).
        let shared = row.map { $0.shortId != nil && folderSharer(of: $0, in: rows) != nil }
        // The chat counts as open as the window shows it, so in Fixed that's the picked chat,
        // not a frame of the hidden panel layout.
        let shown = SessionID(sessionId).map(layout.chatShown) ?? false
        return ActionContext(
            chatOpen: shown, hasOverview: layout.hasOverview, folderShared: shared ?? false,
            apps: installedApps().map(\.app), running: isRunning(sessionId),
            slashFavourites: settings.slashCommands, slashRecent: history.recentSlash)
    }

    // True while a call of this runner on the session did not end, or while a session command
    // locks the session.
    package func isRunning(_ sessionId: String) -> Bool {
        running.contains(sessionId) || actions.isRunning(sessionId)
    }

    package var globalContext: GlobalContext {
        GlobalContext(
            resumable: registry.rows.filter(\.resumable).count,
            resumeAllRunning: resumingAll || actions.resumeAllRunning)
    }

    // The app of Open project with no menu choice, for the key of Open project. nil when no
    // installed app can be the default (Settings.defaultProjectApp).
    package var defaultProjectApp: ProjectAppID? {
        settings().defaultProjectApp(installedApps().map(\.app))
    }

    // MARK: - The runs

    // Run the action on the session, with the choice of a menu.
    package func run(_ id: ActionID, _ sessionId: String, arg: MenuArg? = nil) {
        let row = row(sessionId)
        let ctx = context(sessionId)
        let asked = keyboard.ask()
        switch RunPlan.plan(id, row, ctx, arg: arg) {
        case .none:
            break
        case .openChat:
            layout.openChat(sessionId)
        case .openBeside:
            if let session = SessionID(sessionId) { layout.apply(.beside(.chat(session))) }
        case .openPanel:
            if let session = SessionID(sessionId) { layout.apply(.ownPanel(.chat(session))) }
        case .closeChat:
            if let session = SessionID(sessionId) { layout.apply(.close(.chat(session))) }
        case .showInfo(let session):
            layout.apply(.open(.showInfo(session)))
        case .focusSend(let slash):
            selection.selectedId = sessionId
            // The details of an Overview have the send box too.
            if !detailsInView() { layout.apply(.open(.selectedItem)) }
            focusSendBox(sessionId, slash)
        case .send(let text):
            let key = "\(sessionId) \(text)"
            guard sending.insert(key).inserted else { return }
            let start = messages.sendStarts(sessionId)
            let notice = messages.showUntilHidden(SendBoxModel.sendingLine)
            tasks.start { [weak self] in
                do throws(ActionRefusal) {
                    try await self?.send(sessionId, text)
                } catch {
                    self?.messages.sendFailed(start, error)
                }
                self?.messages.hide(notice)
                self?.sending.remove(key)
            }
        case .mark(let action):
            mark(action, sessionId)
        case .rename:
            if let row { dialogs.rename(row, runner: self) }
        case .call(let call, let confirm, let after):
            guard let row else { return }
            let shared = ctx.folderShared
            // The mark is on at once, so a second click sees the session as running. Only the
            // call that set the mark removes it.
            let owns = running.insert(sessionId).inserted
            tasks.start { [weak self] in
                await self?.runCall(
                    call, confirm: confirm, after: after, row, folderShared: shared, owns: owns,
                    asked: asked)
            }
        }
    }

    package func runGlobal(_ id: GlobalActionID) {
        switch id {
        case .newSession:
            dialogs.newSession(runner: self)
        case .resumeAll:
            guard ActionModel.globalState(.resumeAll, globalContext).enabled else { return }
            resumingAll = true
            let asked = keyboard.ask()
            tasks.start { [weak self] in
                await self?.resumeAll(asked)
                self?.resumingAll = false
            }
        }
    }

    // The quit: the tasks of the runs that did not end get a cancel. A command that runs stops
    // through SessionActions.stop.
    package func stop() { tasks.stop() }

    // Type the text into the session. A /rename clears the local name, and a slash command goes
    // into the recent slash commands (RenameRules.afterSend). onWritten runs once the session has
    // the text and its Return, which can be some seconds before the end.
    package func send(
        _ sessionId: String, _ text: String, onWritten: @escaping @MainActor () -> Void = {}
    ) async throws(ActionRefusal) {
        do throws(InputRefusal) {
            try await input.send(sessionId, text, onWritten: onWritten)
        } catch {
            throw .input(error)
        }
        let after = RenameRules.afterSend(text)
        // A failed clear changes nothing.
        if after.clearAlias { _ = registry.setAlias(sessionId, nil) }
        if after.rememberSlash { changeHistory { $0.rememberingSlash(text) } }
    }

    // Link the Overviews to the runner: a double-click on a row runs Open, a right-click shows
    // the row menu on the Bifrost menu, the starts of New session show as Starting rows, and a
    // failure that the Selected Item panel can't show goes to their error line.
    package func attach(_ overviews: OverviewModel, menu: BifrostMenu) {
        overviews.open = { [weak self] in self?.run(.open, $0) }
        overviews.openTerminal = { [weak self] in self?.run(.openInTerminal, $0) }
        look = { [weak overviews] in overviews?.look($0) }
        mark = { [weak overviews] in overviews?.mark($0, [$1]) }
        overviews.starting = { [weak self] in self?.starter.starting ?? [] }
        overviews.actionNotice = { [weak self] in self?.messages.notice }
        overviews.actionError = { [weak self] in self?.messages.error }
        overviews.closeActionError = { [weak self] in self?.messages.closeError() }
        overviews.showRowMenu = { [weak self, weak menu] row, point, view in
            guard let self, let menu else { return }
            RowMenu.show(row, at: point, in: view, runner: self, menu: menu)
        }
    }

    // MARK: - The steps of the dialogs

    // The folder check of the New session dialog.
    package func dirInfo(_ path: String) async -> DirInfo {
        await actions.dirInfo(path)
    }

    // The folders of the New session dialog.
    package var recentDirectories: [String] {
        history.recentDirectories(registry.rows)
    }

    // Set or clear the local name of the session.
    package func setAlias(_ sessionId: String, _ alias: String?) throws(ActionRefusal) {
        guard registry.setAlias(sessionId, alias) else { throw .unknownSession }
    }

    // MARK: - The calls

    // The answer of the Delete dialog: no, or yes with the counts that the dialog showed.
    private enum DeleteAnswer {
        case cancelled
        case confirmed(SeenCounts?)
    }

    // Run one call. Delete runs the check for unmerged work first and asks with its result. Take
    // control and Delete get confirmed: true only after a click on the confirm button. owns is
    // true when this call set the running mark of the session.
    private func runCall(
        _ call: ApiCall, confirm: ConfirmText?, after: AfterCall, _ row: SessionRow,
        folderShared: Bool, owns: Bool, asked: KeyboardHold.Ask
    ) async {
        var asked = asked
        let sessionId = row.sessionId
        var deleting = false
        defer {
            if deleting {
                messages.endDelete()
            }
            if owns { running.remove(sessionId) }
        }
        do throws(ActionRefusal) {
            var confirmed = false
            var seen: SeenCounts?
            var confirm = confirm
            if call == .stop, confirm == nil { confirm = await freshStopText(row) }
            if call == .remove {
                guard
                    case .confirmed(let counts) = await askDelete(
                        row, folderShared: folderShared, asked: asked)
                else { return }
                (confirmed, seen) = (true, counts)
            } else if let confirm {
                confirmed = await dialogs.confirm(
                    confirm, takesKeyboard: !keyboard.stays(since: asked), openFolder: nil
                ) {
                    messages.dialogBusy()
                }
                guard confirmed else { return }
                asked = keyboard.ask()
            }
            switch call {
            case .remove:
                messages.startDelete()
                deleting = true
                _ = try await actions.run(.remove(sessionId, confirmed: confirmed, seen: seen))
            case .handOver:
                await runHandOver(row, asked)
            default:
                try await runOther(call, sessionId, confirmed: confirmed)
            }
            switch after {
            case .closeChat: closeChat(sessionId)
            case .closeWindow:
                if let session = SessionID(sessionId) { layout.apply(.close(.chat(session))) }
            case .restartChat: chats?.terminal(sessionId)?.restart()
            // The resume only ends well once the row runs again, so the open finds it ready. A
            // resume that times out fails with its own error and opens nothing.
            case .restartAndOpenChat:
                chats?.terminal(sessionId)?.restart()
                if let session = SessionID(sessionId) {
                    keyboard.open(.chat(session), in: layout, since: asked)
                }
            case .none: break
            }
            // The restart comes first, so an ended chat waits again. The chat does not attach while
            // Take control runs. The finish makes it attach to the moved session. Its first output
            // ends the loader.
            if call == .takeControl { loader(sessionId, .finish) }
        } catch {
            messages.showError(error, asked: asked)
            // A failed Delete closes the chat when the row went (a failed deferred claude rm).
            if deleting, RunPlan.afterFailedDelete(sessionId, rows: registry.rows) == .closeChat {
                closeChat(sessionId)
            }
        }
    }

    // A row can be a whole poll behind, so a Stop that wouldn't ask reads the session list once
    // more: a turn that has just begun would end without a question.
    private func freshStopText(_ row: SessionRow) async -> ConfirmText? {
        _ = await registry.checkActive()
        return self.row(row.sessionId).flatMap { Confirm.text(.stop, $0) }
    }

    // The check for unmerged work and the confirmation of a Delete. A folder that another
    // session uses stays, so it gets no check. The folder can stop being shared while the dialog
    // shows: the Delete then runs claude rm, so the Delete runs the check and asks again with the
    // work that the check finds. A session that went meanwhile needs no answer. The check can take
    // a while, so the dialog leaves the keyboard with somebody who went on typing.
    private func askDelete(_ row: SessionRow, folderShared: Bool, asked: KeyboardHold.Ask) async
        -> DeleteAnswer
    {
        let sessionId = row.sessionId
        var shared = folderShared
        var asked = asked
        while true {
            var check = DeleteCheck.shared
            var seen: SeenCounts?
            if !shared {
                let checking = messages.showUntilHidden(Self.checkingNotice)
                let result = await actions.deleteCheck(sessionId)
                messages.hide(checking)
                check = result.map(DeleteCheck.checked) ?? .failed
                seen = result.flatMap(SeenCounts.init)
            }
            guard let now = self.row(sessionId),
                var text = Confirm.text(.delete(check), now)
            else { return .cancelled }
            if !unsent.message(sessionId).isEmpty { text.body += Self.unsentGoes }
            let openFolder: (() -> Void)? =
                text.openFolder == nil ? nil : { [weak self] in self?.openWorktree(sessionId) }
            let isConfirmed = await dialogs.confirm(
                text, takesKeyboard: !keyboard.stays(since: asked), openFolder: openFolder
            ) {
                messages.dialogBusy()
            }
            guard isConfirmed else { return .cancelled }
            asked = keyboard.ask()
            guard shared, !context(sessionId).folderShared else { return .confirmed(seen) }
            shared = false
        }
    }

    // The calls other than Delete.
    private func runOther(_ call: ApiCall, _ sessionId: String, confirmed: Bool)
        async throws(ActionRefusal)
    {
        switch call {
        case .interrupt:
            do throws(InputRefusal) {
                try await input.interrupt(sessionId)
            } catch {
                throw .input(error)
            }
        case .stop:
            _ = try await actions.run(.stop(sessionId))
        case .resume:
            _ = try await actions.run(.resume(sessionId))
        case .takeControl:
            // The chat opens at once with the loader, and the row is selected. A failure ends the
            // loader and closes the chat.
            selection.selectedId = sessionId
            loader(sessionId, .start)
            layout.openChat(sessionId)
            do throws(ActionRefusal) {
                _ = try await actions.run(.takeControl(sessionId, confirmed: confirmed))
            } catch {
                loader(sessionId, .stop)
                if let session = SessionID(sessionId) { layout.apply(.close(.chat(session))) }
                throw error
            }
        case .openInTerminal:
            let notice = try await terminals.openInTerminal(sessionId)
            look(sessionId)
            if let notice { messages.notify(notice) }
        case .setPriority(let priority):
            guard registry.setPriority(sessionId, priority) else { throw .unknownSession }
        case .watchAdd(let colour):
            guard registry.watchAdd(sessionId, colour) else { throw .unknownSession }
        case .watchColour(let colour):
            guard registry.watchColour(sessionId, colour) else { throw .unknownSession }
        case .watchRemove:
            guard registry.watchRemove(sessionId) else { throw .unknownSession }
        case .copyId:
            try apps.copySessionId(sessionId)
        case .openProject(let app):
            try await apps.openProject(sessionId, app)
        // runCall runs these.
        case .handOver, .remove:
            break
        }
    }

    // Hand over (docs/behaviour/actions.md, "Hand over"). The notice line shows that the note is
    // on its way until the hand-over ends, and a failure shows its text in the error line. After a
    // good hand-over, the chat of the old session shows the new session and the new row is
    // selected, unless another session was selected meanwhile. Then the hand-over confirms the
    // real state of the old session. Only when each check passes does the old session park, and
    // then the notice line names the new session. A failed check leaves the old session as it is
    // and shows the reason in the error line. An unsent message goes along with the selection, or
    // it would look lost.
    private func runHandOver(_ row: SessionRow, _ asked: KeyboardHold.Ask) async {
        guard let handOver else { return }
        let sessionId = row.sessionId
        let writing = messages.showUntilHidden(Self.handOverNotice)
        let done: HandOverDone
        do throws(HandOverFailure) {
            done = try await handOver.run(row) { spec throws(ActionRefusal) in
                try await starter.startSession(spec)
            }
        } catch {
            messages.hide(writing)
            messages.showError(error.message, asked: asked)
            return
        }
        messages.hide(writing)
        if chatOpen(sessionId), let old = SessionID(sessionId), let new = SessionID(done.sessionId)
        {
            layout.apply(.replace(.chat(old), with: .chat(new)))
        }
        if [nil, sessionId].contains(selection.selectedId) {
            selection.selectedId = done.sessionId
        }
        let message = unsent.message(sessionId)
        if !message.isEmpty, unsent.message(done.sessionId).isEmpty {
            unsent.setMessage(done.sessionId, message)
            unsent.removeMessage(sessionId)
        }
        do throws(ParkRefusal) {
            try await handOver.checkPark(sessionId, after: done)
        } catch {
            messages.showError(error.message, asked: asked)
            return
        }
        do throws(ActionRefusal) {
            _ = try await actions.run(.stop(sessionId))
        } catch {
            messages.showError(
                error, "\(Self.parkFailedNotice) \(error.message)", asked: asked)
            return
        }
        messages.notify("Handed over to \(withoutHiddenCharacters(done.name)).")
    }

    private func resumeAll(_ asked: KeyboardHold.Ask) async {
        do throws(ActionRefusal) {
            guard case .resumedAll(let result) = try await actions.run(.resumeAll) else { return }
            // A chat that's open attaches again. A closed one stays closed.
            for id in result.resumed { chats?.terminal(id)?.restart() }
            // With no resumed session, the failures alone say why: no "Resumed 0 sessions.".
            if !result.resumed.isEmpty || result.failed.isEmpty {
                messages.notify(
                    result.resumed.count == 1
                        ? "Resumed 1 session." : "Resumed \(result.resumed.count) sessions.")
            }
            if !result.failed.isEmpty {
                let lines = result.failed.map {
                    "\(withoutHiddenCharacters($0.name)): \($0.error.message)"
                }
                messages.showError(lines.joined(separator: "; "), asked: asked)
            }
        } catch {
            messages.showError(error, asked: asked)
        }
    }

    // Open the worktree of the session in Finder: the Open worktree button of the Delete dialog.
    // The dialog stays open.
    private func openWorktree(_ sessionId: String) {
        let (apps, asked) = (apps, keyboard.ask())
        tasks.start(last: false) { [weak self] in
            do throws(ActionRefusal) {
                try await apps.openWorktree(sessionId)
            } catch {
                self?.messages.showError(error, asked: asked)
            }
        }
    }

    // MARK: - The chat and the history

    // True when the panel layout has the session's chat open, also while Fixed hides it, so a
    // hand-over replaces the chat where it is.
    private func chatOpen(_ sessionId: String) -> Bool {
        guard let session = SessionID(sessionId) else { return false }
        return layout.layout.isOpen(.chat(session))
    }

    // Close the chat of a session that a Delete removed, and clear its selection, its failed send
    // and its unsent message.
    private func closeChat(_ sessionId: String) {
        unsent.removeMessage(sessionId)
        messages.clearSendFailure(sessionId)
        if let session = SessionID(sessionId) { layout.apply(.close(.chat(session))) }
        if selection.selectedId == sessionId { selection.selectedId = nil }
    }

    private func changeHistory(_ change: (History) -> History) {
        uiState.change { $0.dialogHistory = change($0.dialogHistory) }
    }
}
