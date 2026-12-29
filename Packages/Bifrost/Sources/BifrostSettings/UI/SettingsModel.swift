// The model of Settings (docs/behaviour/settings.md): the saves of the rows with their errors, the
// drafts, what's typed and isn't saved, and the close of the window. The window, its rows and the
// sections read it. Where you are, the search and Back are in SettingsNavigator.
//
// Each change of a row saves at once (save(_:_:)). The tracker counts the save before the first
// await. A failed save shows its reason on its row until the user closes it or a later save of the
// row works. Leaving a page or closing the window drops nothing, so a text that was refused is
// still there with its reason.
//
// Closing the window (saveAndClose()) first ends the edit of the focused text field, so its text
// saves as when you leave the field. Then it saves each draft with text and waits for each save
// that runs. When one was refused, the window stays and goes to that row, and closing it again
// closes it. While the window waits, the search, the pages and the text fields are off, so nothing
// new comes in. A draft that Enter saves is out of the drafts of the close until that save ends, so
// it's never saved a second time.
//
// Settings also shows values that the settings file doesn't keep: the display mode of the window,
// its layout (Panels or Fixed), the installed apps, why the last change of the login item failed
// and the version of the app. The shell gives them at the init, in the links of the model
// (SettingsLinks, Shell.settingsLinks). Each link has a default that does nothing, so a test that
// doesn't give a link opens no app and changes no window. The question of Reset all keys, the state
// of the dialogs and the hook of each open come the same way. With nothing to ask with, Reset all
// keys is off.
//
// Settings > Keyboard keeps the state of its rows here: the recording with its last refusal
// (Recording), and the slot of the last key save. So the state stays when SwiftUI makes the views
// again.
//
// Settings > Modules reads the module system through its links (ModulesLinks), and keeps the
// reason of a refused Load from folder… here (ModulesSectionState). Its page shows only in a build
// with the module host, or one that says why there's none.
//
// Live details and Skills read their state from the live model (LiveModel), and the next open of
// Settings reads each status again.
import AppKit
import BifrostDailyUpdate
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostSessions
import Observation
import SwiftUI

// What the text of a draft or of a text field saves: an edit of the settings, or the reason why
// the text is refused before a save starts.
package enum TextSave {
    case edit((inout Settings) -> Void)
    case refused(String)
}

// The values and the actions of the window and of the services that Settings shows and
// uses, but that the settings file does not keep. The shell gives them at the init of the model.
// The links are an observed value of the model, so a view that reads a link follows a new value
// of the links, and each closure that reads an observed value gives its changes too.
@MainActor
package struct SettingsLinks {
    // Ask the user to confirm, for example before Reset all keys, in the dialog of Bifrost. True:
    // the user confirmed. nil: Reset all keys is off.
    package var confirm: (@MainActor (ConfirmText) async -> Bool)?
    // True while a dialog shows, over the main window or over Settings.
    package var dialogShows: @MainActor () -> Bool
    // The display mode of the window. The window keeps it, not the settings file.
    package var displayMode: @MainActor () -> DisplayMode
    package var requestDisplayMode: @MainActor (DisplayMode) -> Void
    // The layout of the window, Panels or Fixed. It lives in ui-state.json, not the settings
    // file, and the shell makes the switch.
    package var layoutMode: @MainActor () -> LayoutMode
    package var requestLayoutMode: @MainActor (LayoutMode) -> Void
    // The small Bifrost over the rows of Appearance, which shows the layout and the Overview as
    // they're chosen. nil: there's none.
    package var layoutPreview: (@MainActor (LayoutMode, Settings) -> AnyView)?
    // Find the installed apps for a Terminal app setting. It reads the file system, so the model
    // runs it on the blocking executor. nil: the app selects offer only Automatic.
    package var appFinder: (@Sendable (TerminalAppID?) -> GeneralApps)?
    // Why the last change of the login item failed, or nil.
    package var loginItemProblem: @MainActor () -> LoginItemError?
    // Why account usage gets no updates until the user does something (AccountPoller.problem), or
    // nil.
    package var accountUsageProblem: @MainActor () -> AccountUsageProblem?
    // Open the Login Items of System Settings, where the user allows a login item that waits.
    package var openLoginItems: @MainActor () -> Void
    // Runs at each open of Settings, for example to read the state of the login item again.
    package var onOpen: @MainActor () -> Void
    // Open a panel of the main window, such as the Event log.
    package var openPanel: @MainActor (PanelID) -> Void
    // The actions of Settings > Pull requests that reach the Reviews services (ReviewsLinks).
    package var reviews: ReviewsLinks
    // The updater: the version, the last check, Check now and the release notes.
    package var updates: UpdatesLinks
    // The Daily update: the read of the MCP servers, why it does not run, and the open of its
    // panel.
    package var dailyUpdate: DailyUpdateLinks
    // The modules loaded from a folder, in a build with the module host (Settings > Modules).
    package var modules: ModulesLinks

    @MainActor
    package init(
        confirm: (@MainActor (ConfirmText) async -> Bool)? = nil,
        dialogShows: @escaping @MainActor () -> Bool = { false },
        displayMode: @escaping @MainActor () -> DisplayMode = { .window },
        requestDisplayMode: @escaping @MainActor (DisplayMode) -> Void = { _ in },
        layoutMode: @escaping @MainActor () -> LayoutMode = { .panels },
        requestLayoutMode: @escaping @MainActor (LayoutMode) -> Void = { _ in },
        layoutPreview: (@MainActor (LayoutMode, Settings) -> AnyView)? = nil,
        appFinder: (@Sendable (TerminalAppID?) -> GeneralApps)? = nil,
        loginItemProblem: @escaping @MainActor () -> LoginItemError? = { nil },
        accountUsageProblem: @escaping @MainActor () -> AccountUsageProblem? = { nil },
        openLoginItems: @escaping @MainActor () -> Void = {},
        onOpen: @escaping @MainActor () -> Void = {},
        openPanel: @escaping @MainActor (PanelID) -> Void = { _ in },
        reviews: ReviewsLinks = ReviewsLinks(),
        updates: UpdatesLinks = UpdatesLinks(),
        dailyUpdate: DailyUpdateLinks = DailyUpdateLinks(), modules: ModulesLinks = .none
    ) {
        self.confirm = confirm
        self.dialogShows = dialogShows
        self.displayMode = displayMode
        self.requestDisplayMode = requestDisplayMode
        self.layoutMode = layoutMode
        self.requestLayoutMode = requestLayoutMode
        self.layoutPreview = layoutPreview
        self.appFinder = appFinder
        self.loginItemProblem = loginItemProblem
        self.accountUsageProblem = accountUsageProblem
        self.openLoginItems = openLoginItems
        self.onOpen = onOpen
        self.openPanel = openPanel
        self.reviews = reviews
        self.updates = updates
        self.dailyUpdate = dailyUpdate
        self.modules = modules
    }
}

@MainActor
@Observable
package final class SettingsModel {
    // A draft of a text field (SaveTracker.Draft): its row, and what its text saves.
    private struct DraftSaver {
        let row: SettingsRowID
        let save: (String) -> TextSave
    }

    // The result of one save, for its end.
    private enum SaveOutcome: Equatable {
        case saved
        case failed(String)
    }

    @ObservationIgnored package let store: SettingsStore
    // The state of Live details and of the skills, which the side bar and the Setup dialog read
    // too.
    @ObservationIgnored package let live: LiveModel

    // Where you are in the window.
    @ObservationIgnored package let navigator: SettingsNavigator
    // Shows and closes the window. The window sets both.
    @ObservationIgnored package var showWindow: @MainActor () -> Void = {}
    @ObservationIgnored package var closeWindow: @MainActor () -> Void = {}
    // Goes up with each open of the window, so what a page reads from the disk is read again.
    package private(set) var opens = 0
    // Goes up with each Reset of a row, so its text field lets go of what was typed.
    package private(set) var resets: [SettingsRowID: Int] = [:]

    // True while the close of the window waits for the saves.
    package private(set) var isSaving = false
    // The Setup dialog, which shows the introduction again for the Introduction row. It links
    // itself at its init (SetupDialog).
    @ObservationIgnored package weak var setup: SetupDialog?
    // The text of each draft, by the ID of the draft.
    package private(set) var draftTexts: [Int: String] = [:]
    // The reason of the failed save of each row.
    private var errors: [SettingsRowID: String] = [:]
    // The folders the last refusal of a row is about, which its error can show.
    private var errorFolders: [SettingsRowID: [URL]] = [:]
    // The rows whose last refused text is still in its field.
    private var keptTexts: Set<SettingsRowID> = []
    // The state of Settings > Daily update that the settings file does not keep: the servers of
    // the last read and the proposal of the tools.
    @ObservationIgnored package let dailyUpdate = DailyUpdateSectionState()
    // The state of Settings > Modules that the settings file does not keep: a refused load.
    @ObservationIgnored package let modules = ModulesSectionState()

    // Ends the edit of the focused text field, which saves its text before the call returns. The
    // window sets it.
    @ObservationIgnored package var endEditing: () -> Void = {}
    // Tells the number of matches to a screen reader. A test records the texts.
    @ObservationIgnored package var announce: @MainActor (String) -> Void = announceToVoiceOver
    // The values and the actions of the window and of the services (SettingsLinks).
    package var links: SettingsLinks
    // The installed apps of the app selects of General, after the last find. nil before the
    // first find.
    package private(set) var apps: GeneralApps?

    // MARK: Settings > Keyboard

    // A recording of the key recorder: the slot whose key it records, and why it refused the last
    // key of the recording, or nil.
    package struct Recording: Equatable {
        package var slot: KeySlot
        package var refusal: String?
        // The slot that has the refused key already.
        package var conflict: KeySlot?

        package init(slot: KeySlot, refusal: String? = nil, conflict: KeySlot? = nil) {
            self.slot = slot
            self.refusal = refusal
            self.conflict = conflict
        }
    }

    // The recording of now, or nil. Only the row of its slot shows the recorder.
    package var recording: Recording?
    // The slot of the last save of a key, or nil for Reset all keys. The error shows on the line of
    // this slot, or at the top of the page.
    package var keyErrorSlot: KeySlot?
    // The runs of keys that are open, by their names (KeyTable).
    package var openRuns: Set<String> = []

    // The work area and the example that were removed last, until they're put back or Settings
    // closes.
    package var removedArea: RemovedItem<WorkArea>?
    package var removedExample: RemovedItem<String>?

    // What's typed in the text fields and isn't saved, by row and field.
    @ObservationIgnored private var typedTexts: [TypedField: DraftText] = [:]

    private struct TypedField: Hashable {
        var row: SettingsRowID
        var field: String
    }

    func typed(_ row: SettingsRowID, _ field: String) -> DraftText {
        let key = TypedField(row: row, field: field)
        if let text = typedTexts[key] { return text }
        let text = DraftText()
        typedTexts[key] = text
        return text
    }

    // The field of the row that still has a refused text, or nil.
    func refusedField(in row: SettingsRowID) -> String? {
        typedTexts.filter { $0.key.row == row && $0.value.isRefused }.map(\.key.field).min()
    }

    private func refusal(in row: SettingsRowID) -> String? {
        refusedField(in: row).flatMap { typed(row, $0).refusal }
    }

    @ObservationIgnored private var tracker = SaveTracker<SettingsRowID>()
    @ObservationIgnored private var drafts: [Int: DraftSaver] = [:]
    // The waits of the close for the end of a save.
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    // The problems that a close went to instead of closing, so the next close goes through. A new
    // one is shown again.
    @ObservationIgnored private var shownProblems: [SettingsRowID: String] = [:]
    // The drafts that Enter saves now, with the number of each save. The close doesn't get them.
    @ObservationIgnored private var taken: [Int: Int] = [:]
    // The task that follows the changes of the settings, also the ones from outside Settings.
    @ObservationIgnored private var settingsFollow: Task<Void, Never>?
    // The number of the last find of the installed apps. Only the last find sets apps.
    @ObservationIgnored private var appFinds = 0
    // The Terminal app that the last find was for.
    @ObservationIgnored private var foundFor: TerminalAppID?

    package init(
        store: SettingsStore, live: LiveModel = LiveModel(),
        links: SettingsLinks = SettingsLinks(), navigator: SettingsNavigator? = nil
    ) {
        self.store = store
        self.navigator = navigator ?? SettingsNavigator()
        self.live = live
        self.links = links
        self.navigator.entries = { [weak self] in self?.entries ?? [] }
        self.navigator.changes = { [weak self] in self?.changes(keeping: $0) ?? [] }
        self.navigator.unfold = { [weak self] in self?.unfold($0) }
        let changes = Observations { store.settings }
        settingsFollow = Task { [weak self] in
            for await _ in changes { self?.settingsChanged() }
        }
    }

    isolated deinit {
        settingsFollow?.cancel()
    }

    // MARK: - The window

    // Show Settings where it was. While its close waits for a save, nothing can move under it.
    package func open() {
        guard !isSaving else { return }
        showWindow()
    }

    // Open Settings at a page or a row, with the way back to where the link was.
    package func open(_ target: SettingsTarget, from origin: SettingsOrigin? = nil) {
        guard !isSaving else { return }
        navigator.open(target, from: origin)
        showWindow()
    }

    // The Introduction row asks the Setup dialog to show the introduction again. The request
    // changes no setting.
    package func showIntroduction() {
        setup?.showIntroduction()
    }

    package func windowOpened() {
        opens += 1
        links.onOpen()
        live.settingsOpened()
        Task { await findApps() }
    }

    // The window closed. What's typed and not valid yet stays in its field with the reason, for the
    // next open, as closing a window isn't a decision to throw it away.
    package func windowClosed() {
        recording = nil
        removedArea = nil
        removedExample = nil
        // These say why a button did nothing or what it did, which is old news at the next open.
        modules.loadError = nil
        modules.installError = nil
        modules.refusals = [:]
        dailyUpdate.readError = nil
        dailyUpdate.sourceNote = nil
        // A client ID only counts once Use this app has taken it, and the field shows the one
        // that's in use otherwise.
        modules.ownClientIDDraft = nil
        modules.ownAppRefusal = nil
        navigator.closed()
        live.settingsClosed()
    }

    // MARK: - Settings > General

    // Find the installed apps for the Terminal app setting of now: at each open of the window and
    // after each change of the Terminal app, as a search can show the menus on any page. A find
    // that ends after a later find changes nothing.
    package func findApps() async {
        guard let finder = links.appFinder else { return }
        appFinds += 1
        let number = appFinds
        let terminal = store.settings.terminalApp
        foundFor = terminal
        let found = await BlockingExecutor.run { finder(terminal) }
        guard number == appFinds, found != apps else { return }
        apps = found
    }

    // Find the apps again when the last find was for another Terminal app.
    private func findAppsAgain() async {
        guard appFinds > 0, foundFor != store.settings.terminalApp else { return }
        await findApps()
    }

    // MARK: - The rows

    // The reason of the failed save of the row, or nil.
    package func error(of row: SettingsRowID) -> String? {
        errors[row]
    }

    // The folders that the error of the row is about, while it shows.
    package func errorFolders(of row: SettingsRowID) -> [URL] {
        errors[row] == nil ? [] : errorFolders[row] ?? []
    }

    // The user closed the error of the row.
    package func closeError(_ row: SettingsRowID) {
        errors[row] = nil
        tracker.forget(row)
    }

    // Start a save of the row: the store edits the settings with change. The tracker counts the
    // save at once, so a close that starts later waits for it. The task gives true when the save
    // worked.
    @discardableResult
    package func save(
        _ row: SettingsRowID, _ change: @escaping (inout Settings) -> Void
    ) -> Task<Bool, Never> {
        let number = begin(row)
        return Task { await self.finish(number, row: row, change) }
    }

    // Put the row back to its default. What's half typed in its field goes too, since that's what
    // the button says it does. The Daily update's times depend on each other, so a default can be
    // refused as any other time is.
    package func reset(_ row: SettingsRow) {
        guard let value = row.value, let id = row.ids.first else { return }
        resets[id, default: 0] += 1
        while let field = refusedField(in: id) { giveUp(id, field) }
        if let reason = value.refusal(store.settings) {
            refuse(id, reason: reason)
        } else {
            save(id, value.reset)
        }
    }

    // A save of the row that is refused before it starts, for example a text that is not a
    // number. The row shows the reason, and a close counts the failure.
    // keepsText: the refused text is still in its field. folders: the ones to look at.
    package func refuse(
        _ row: SettingsRowID, reason: String, keepsText: Bool = false, folders: [URL] = []
    ) {
        end(begin(row), row: row, .failed(reason))
        errorFolders[row] = folders
        if keepsText { keptTexts.insert(row) }
    }

    // The edit of a field ended with a text that can't be saved. The field keeps it, and the row
    // keeps the reason until the text is put right or given up, also when another field of the row
    // saves.
    func refuse(_ row: SettingsRowID, _ field: String, reason: String) {
        typed(row, field).refusal = reason
        refuse(row, reason: reason, keepsText: true)
    }

    // The save of the text of a field failed. The field still has the text, so it counts as a
    // refused one, and shows which field of the row it is.
    func saveFailed(_ row: SettingsRowID, _ field: String) {
        guard let reason = errors[row] else { return }
        typed(row, field).refusal = reason
        keptTexts.insert(row)
    }

    // The field shows the saved value again, so the reason for its own text goes. One that another
    // field of the row gave stays.
    func giveUp(_ row: SettingsRowID, _ field: String) {
        let text = typed(row, field)
        let reason = text.refusal
        text.clear()
        guard let reason, errors[row] == reason else { return }
        if let left = refusal(in: row) { errors[row] = left } else { closeError(row) }
    }

    // What a row says about a text it still has and couldn't save.
    package static func notSaved(_ reason: String) -> String { "Not saved. \(reason)" }

    // The error of a row as it shows.
    package func errorText(of row: SettingsRowID) -> String? {
        error(of: row).map { keptTexts.contains(row) ? Self.notSaved($0) : $0 }
    }

    // MARK: - The drafts

    package func draftText(_ id: Int) -> String {
        draftTexts[id] ?? ""
    }

    // The user changed the text of a draft field. save gives what a text saves. A new text
    // clears the error of the row. While a close waits, the field takes no new text.
    package func editDraft(
        _ id: Int, row: SettingsRowID, text: String, save: @escaping (String) -> TextSave
    ) {
        guard !isSaving else { return }
        drafts[id] = DraftSaver(row: row, save: save)
        guard draftTexts[id] != text else { return }
        // A new text is a new draft for the close, also while Enter saves the old text.
        taken[id] = nil
        draftTexts[id] = text
        shownProblems = [:]
        tracker.addDraft(id, row: row, text: text)
        if errors[row] != nil { errors[row] = nil }
    }

    // Esc in a draft field gives its text up, as the close would save it. False with nothing typed,
    // so that Esc goes on and closes the window.
    package func giveUpDraft(_ id: Int) -> Bool {
        guard let saver = drafts[id], !draftText(id).isEmpty else { return false }
        editDraft(id, row: saver.row, text: "", save: saver.save)
        return true
    }

    // Save the text of a draft now, for example at Enter. A good save empties the field. While
    // the save runs, the draft is out of the drafts of the close, and a failed save puts it back.
    // nil: nothing to save, the save of the text runs, or the text is refused before a save starts.
    @discardableResult
    package func saveDraft(_ id: Int) -> Task<Bool, Never>? {
        guard !isSaving, taken[id] == nil, let saver = drafts[id], let text = draftTexts[id],
            !text.trimmed().isEmpty
        else { return nil }
        // The draft leaves the tracker before the save starts, so the save gives the state of
        // the row.
        tracker.removeDraft(id)
        return startDraft(id, saver, text: text, taken: true)
    }

    // MARK: - The close

    // The window is asked to close: end the edit of the focused field, save the drafts, wait for
    // each save, then close. When a row has a failed save, the window goes to it, as it can be on
    // another page. It asks once: with nothing new to save, the next close goes through and keeps
    // what's typed. True when the window closed.
    @discardableResult
    package func saveAndClose() async -> Bool {
        guard !isSaving else { return false }
        endEditing()
        isSaving = true
        defer { isSaving = false }
        var settled = false
        defer { if !settled { tracker.cancelSettle() } }
        while true {
            switch tracker.settle() {
            case .save(let list):
                // The tracker must count each save of a draft before the next settle.
                for draft in list {
                    guard let saver = drafts[draft.id] else { continue }
                    startDraft(draft.id, saver, text: draft.text)
                }
            case .wait:
                await nextSaveEnd()
                if Task.isCancelled { return false }
            case .done(let ok):
                settled = true
                guard ok || shownProblems == errors else {
                    shownProblems = errors
                    revealProblem()
                    return false
                }
                closeWindow()
                return true
            }
        }
    }

    // MARK: - The saves

    private func begin(_ row: SettingsRowID) -> Int {
        tracker.started(row: row)
    }

    private func finish(
        _ number: Int, row: SettingsRowID, _ change: @escaping (inout Settings) -> Void
    ) async -> Bool {
        let outcome: SaveOutcome
        defer { end(number, row: row, outcome) }
        do {
            try await store.edit(change)
            outcome = .saved
        } catch {
            outcome = .failed(error.message)
        }
        return outcome == .saved
    }

    // Start the save of the text of a draft. The tracker counts it now, before any await. taken:
    // Enter starts the save, and the draft is out of the drafts of the close until the save ends.
    @discardableResult
    private func startDraft(
        _ id: Int, _ saver: DraftSaver, text: String, taken: Bool = false
    ) -> Task<Bool, Never>? {
        let number = begin(saver.row)
        switch saver.save(text) {
        case .refused(let reason):
            end(number, row: saver.row, .failed(reason))
            keptTexts.insert(saver.row)
            if taken { putBack(id, saver.row, text: text) }
            return nil
        case .edit(let change):
            if taken { self.taken[id] = number }
            return Task { await self.finishDraft(number, id: id, text: text, saver.row, change) }
        }
    }

    private func finishDraft(
        _ number: Int, id: Int, text: String, _ row: SettingsRowID,
        _ change: @escaping (inout Settings) -> Void
    ) async -> Bool {
        let outcome: SaveOutcome
        defer { end(number, row: row, outcome) }
        do {
            try await store.edit(change)
            outcome = .saved
            release(id, number)
            // The field is empty again before the save ends, so the close doesn't save the text
            // again. A text that the user typed during the save stays.
            if draftTexts[id] == text, drafts[id] != nil {
                draftTexts[id] = ""
                tracker.addDraft(id, row: row, text: "")
            }
        } catch {
            outcome = .failed(error.message)
            if release(id, number) { putBack(id, row, text: text) }
        }
        return outcome == .saved
    }

    // The save of a draft ended. True when Enter started it and the draft was still taken: a
    // new text gives the draft back to the close at once (editDraft).
    @discardableResult
    private func release(_ id: Int, _ number: Int) -> Bool {
        guard taken[id] == number else { return false }
        taken[id] = nil
        return true
    }

    // The save that Enter started failed: the draft is a draft of the close again, while the field
    // still has its text.
    private func putBack(_ id: Int, _ row: SettingsRowID, text: String) {
        guard draftTexts[id] == text, drafts[id] != nil else { return }
        tracker.addDraft(id, row: row, text: text)
    }

    // The end of a save. The row shows the result only when the tracker says that the save
    // gives the state of the row. The close waits for this end.
    private func end(_ number: Int, row: SettingsRowID, _ outcome: SaveOutcome) {
        // Another field of the row can still have a refused text. A reason that the user closed
        // doesn't come back.
        let left = outcome == .saved && errors[row] != nil ? refusal(in: row) : nil
        if tracker.ended(save: number, ok: outcome == .saved && left == nil) {
            if left == nil, keptTexts.contains(row) { keptTexts.remove(row) }
            switch outcome {
            case .saved where left != nil:
                errors[row] = left
                keptTexts.insert(row)
            case .saved: if errors[row] != nil { errors[row] = nil }
            case .failed(let reason):
                errors[row] = reason
                if !isSaving { shownProblems = [:] }
            }
        }
        wakeWaiters()
    }

    private func nextSaveEnd() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wakeWaiters() }
        }
    }

    private func wakeWaiters() {
        let list = waiters
        waiters = []
        for waiter in list { waiter.resume() }
    }

    // A new Terminal app changes the choices of the menus. Developer mode going off also drops the
    // reason of a refused load and the refused caps of the loaded modules, which only show while
    // it's on.
    private func settingsChanged() {
        Task { await findAppsAgain() }
        guard !store.settings.developerMode else { return }
        if modules.loadError != nil { modules.loadError = nil }
        let caps = ModulesSection.loadedCapRow
        while let field = refusedField(in: caps) { giveUp(caps, field) }
    }

    private static func announceToVoiceOver(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }
}
