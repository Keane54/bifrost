// Settings > Pull requests (docs/behaviour/reviews.md, "Settings > Pull requests"): the watch of
// GitHub, its limits and the list of repositories to ignore, one row for each label of
// ReviewsSettingsRow, in that order. Each change saves through the model (SettingsModel.save), so a
// refusal shows on its row.
//
// Each turn-on of Watch GitHub and of the four settings of the automatic work on the PRs of the
// user ("Address comments on my PRs automatically", "Resolve merge conflicts automatically", "Push
// resolved merges automatically" and "Fix failed checks automatically") asks first with the confirm
// dialog of the window (SettingsLinks.confirm). A Cancel saves nothing, and with no confirm dialog
// the box cannot turn on. A turn-off saves at once. After a confirmed turn-on of one of the four
// settings saves, the section tells the Reviews services through the link of that setting
// (ReviewsLinks), and they record the consent of the user for that work. Only this call records a
// consent: another write of the setting (a settings file, an import) gives none.
//
// The ignore list works like the list of slash commands: a field with Add, and the entries under
// it, each with a Remove button. The field holds a draft: Enter and Add save it at once, and
// closing Settings saves it too. A refused entry shows its reason (IgnoreRule.refusal) on the row.
//
// Folders that rounds may read works the same way, with the reasons of AddedFolder. It's the only
// way to open one more folder to a round.
//
// Saved copies lists what Bifrost kept of the pull requests it's finished with (SavedCopies): the
// pull request, why, the size, Show in Finder and Delete, which asks first.
//
// Remove all clones asks first, then deletes Bifrost's own copies of the repositories through
// the Reviews services (ReviewsLinks.removeClones). A failure shows on its row, and so do the
// clones that stay because there's saved work in them.
//
// Ticket edits ticks the fields a proposal may edit and picks the board's write tool for each.
// The values live in the Daily update block next to the board, so each change saves there, and
// the picker offers the write tools of the board from the last read of the servers, which the
// row's own Find servers starts as the one in Settings > Daily update does (the two share
// DailyUpdateSectionState).
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLook
import BifrostSessions
import SwiftUI

// The actions of Settings > Pull requests that reach the Reviews services. The shell gives them in
// the links of the model (SettingsLinks.reviews). Each link has a default that does nothing.
@MainActor
package struct ReviewsLinks {
    // The user turned one of these on with its confirm, and the setting saved. The Reviews services
    // record the consent.
    package var confirmed: @MainActor (AutomaticSwitch) -> Void
    // True when the gh login has no workflow scope and Bifrost knows it (ReviewsWatcher.
    // lacksWorkflowScope). The settings of the comments, of the merge and of the CI fix warn then.
    package var workflowScopeMissing: @MainActor () -> Bool
    // Read the scopes of the gh login again and wait for the answer. The turn-on of a setting that
    // pushes to the branch calls it before its confirm.
    package var readScopes: @MainActor () async -> Void
    // The home folder of the user, which a folder for the rounds to read is checked against, or
    // nil while the Reviews services don't run.
    package var userHome: @MainActor () -> URL?
    // The user confirmed Remove all clones. The Reviews services delete the clones. The result
    // is the friendly text of a failure or of the clones that stay, or nil when all of them went.
    package var removeClones: @MainActor () async -> String?
    // The clones that the last removal left because git couldn't read them.
    package var damagedClones: @MainActor () -> [URL]
    // Who git commits as in each clone, "" where it has nobody, or nil while nobody can tell.
    package var identities: @MainActor () async -> [RepoName: String]?
    // The saved copies.
    package var copies: SavedCopiesLinks
    // Where Explain doesn't ask.
    package var explain: ExplainLinks

    package init(
        confirmed: @escaping @MainActor (AutomaticSwitch) -> Void = { _ in },
        removeClones: @escaping @MainActor () async -> String? = { nil },
        damagedClones: @escaping @MainActor () -> [URL] = { [] },
        identities: @escaping @MainActor () async -> [RepoName: String]? = { [:] },
        copies: SavedCopiesLinks = SavedCopiesLinks(),
        workflowScopeMissing: @escaping @MainActor () -> Bool = { false },
        readScopes: @escaping @MainActor () async -> Void = {},
        userHome: @escaping @MainActor () -> URL? = { nil },
        explain: ExplainLinks = ExplainLinks()
    ) {
        self.confirmed = confirmed
        self.removeClones = removeClones
        self.damagedClones = damagedClones
        self.identities = identities
        self.copies = copies
        self.workflowScopeMissing = workflowScopeMissing
        self.readScopes = readScopes
        self.userHome = userHome
        self.explain = explain
    }
}

// The repositories where Explain doesn't ask. The defaults show none, as while Explain is off.
package struct ExplainLinks {
    // In their order.
    package var always: @MainActor () -> [RepoName]
    package var remove: @MainActor (RepoName) -> Void

    package init(
        always: @escaping @MainActor () -> [RepoName] = { [] },
        remove: @escaping @MainActor (RepoName) -> Void = { _ in }
    ) {
        self.always = always
        self.remove = remove
    }
}

// A saved copy, as its row shows it.
package struct SavedCopyRow: Sendable, Equatable, Identifiable {
    package let id: String
    // The pull request, or the ID when its note can't be read.
    package let title: String
    // Why it was kept.
    package let why: String
    // What Show in Finder shows.
    package let shown: URL?
    // False when only commits are left, which have no size of their own.
    package let hasFolder: Bool

    package init(id: String, title: String, why: String, shown: URL?, hasFolder: Bool) {
        self.id = id
        self.title = title
        self.why = why
        self.shown = shown
        self.hasFolder = hasFolder
    }
}

// The calls of the Saved copies row. The defaults show an empty list.
package struct SavedCopiesLinks {
    // nil while nobody can tell, as without Claude Code.
    package var list: @MainActor () async -> [SavedCopyRow]?
    // The space on the disk of the copy with the ID.
    package var size: @MainActor (String) async -> UInt64?
    package var show: @MainActor (URL) -> Void
    // The user confirmed Delete. The result is the friendly text of a failure, or nil.
    package var delete: @MainActor (String) async -> String?

    package init(
        list: @escaping @MainActor () async -> [SavedCopyRow]? = { [] },
        size: @escaping @MainActor (String) async -> UInt64? = { _ in nil },
        show: @escaping @MainActor (URL) -> Void = { _ in },
        delete: @escaping @MainActor (String) async -> String? = { _ in nil }
    ) {
        self.list = list
        self.size = size
        self.show = show
        self.delete = delete
    }
}

@MainActor
package struct ReviewsSection {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    // A setting whose each turn-on asks first.
    package enum Confirmed: Sendable, Equatable {
        case watch
        case automatic(AutomaticSwitch)

        package var row: ReviewsSettingsRow {
            switch self {
            case .watch: .watch
            case .automatic(let work): work.row
            }
        }

        package var setting: WritableKeyPath<Settings, Bool> {
            switch self {
            case .watch: \.reviewsWatch
            case .automatic(let work): work.setting
            }
        }

        package var confirm: ConfirmText {
            switch self {
            case .watch: ReviewsSection.watchConfirm
            case .automatic(.autoFix): ReviewsSection.autoFixConfirm
            case .automatic(.resolveConflicts): ReviewsSection.resolveConflictsConfirm
            case .automatic(.pushMerges): ReviewsSection.pushMergesConfirm
            case .automatic(.fixCI): ReviewsSection.fixCIConfirm
            }
        }

        // True for the settings whose rounds can push a change of a workflow file: Bifrost warns
        // about the workflow scope of the gh login at their row and at their turn-on.
        var pushesChanges: Bool { self != .watch }

        // The confirm of the turn-on. With the warning about the workflow scope when the setting
        // pushes changes and the gh login has no such scope.
        package func confirm(workflowScopeMissing: Bool) -> ConfirmText {
            var text = confirm
            if workflowScopeMissing && pushesChanges {
                text.body += "\n\n" + ReviewsSection.workflowScopeHint
            }
            return text
        }
    }

    // MARK: - The texts

    // It only promises what happens for everybody. Watching starts none of the automatic work by
    // itself, and what you agreed to before goes on, so the question names neither.
    nonisolated package static let watchConfirm = ConfirmText(
        title: "Watch GitHub?",
        body: "Checks your review requests and pull requests every few minutes with your gh login. "
            + "Repositories are copied to this Mac, and each copy asks for trust once. Huginn's "
            + "reviews start on a click and stay on this Mac until you send them. Work on your own "
            + "pull requests is only automatic where you turn it on.",
        confirm: "Turn on")

    nonisolated package static let autoFixConfirm = ConfirmText(
        title: "Address comments automatically?",
        body: "Huginn fixes or answers each new review comment. Fixes are pushed to your "
            + "branch, replies posted and conversations resolved. Never force-pushes, merges or "
            + "approves. Earlier comments wait for Address comments.",
        confirm: "Turn on")

    nonisolated package static let resolveConflictsConfirm = ConfirmText(
        title: "Resolve merge conflicts automatically?",
        body: "Huginn merges the base branch in a separate copy and resolves the conflicts, "
            + "once for each new conflict. The merge stays on this Mac until you push or discard "
            + "it. Never rebases or force-pushes. Includes pull requests that have conflicts now.",
        confirm: "Turn on")

    nonisolated package static let pushMergesConfirm = ConfirmText(
        title: "Push resolved merges automatically?",
        body: "Merges are pushed before you see them, unless something requires attention, such as "
            + "a push that may dismiss an approval. Merges that are waiting now stay until you "
            + "push them.",
        confirm: "Turn on")

    nonisolated package static let fixCIConfirm = ConfirmText(
        title: "Fix failed checks automatically?",
        body: "When GitHub Actions fails, Huginn reads the logs and your code, then pushes a "
            + "fix to your branch or re-runs flaky jobs. Unclear cases become a question. At most "
            + "two fixes and one re-run for each commit you push. Includes pull requests that are "
            + "failing now.",
        confirm: "Turn on")

    nonisolated package static let removeClonesConfirm = ConfirmText(
        title: "Remove all copies?",
        body: "Deletes Bifrost's copies of your repositories, Huginn's sessions that use them and "
            + "queued reviews. Work that isn't on GitHub moves to Saved copies, and the copy of "
            + "that repository is kept. Your own checkouts and pending reviews on GitHub aren't "
            + "touched.",
        confirm: "Remove")

    nonisolated package static let removeClonesHint =
        "Saved work and your own checkouts aren't touched."

    nonisolated package static let savedCopiesHint =
        "Copies of finished pull requests with work that isn't on GitHub. Kept until you delete "
        + "them."

    // Each identity with the clones that have it, in the order of the clones.
    nonisolated package static func identityLines(
        _ clones: [RepoName: String]
    ) -> [(who: String, repos: String)] {
        let sorted = clones.sorted { $0.key < $1.key }
        var seen: Set<String> = []
        return sorted.map(\.value).filter { seen.insert($0).inserted }.map { who in
            let repos = sorted.filter { $0.value == who }.map(\.key.description)
            return (who.isEmpty ? "Not set" : who, repos.joined(separator: ", "))
        }
    }

    nonisolated package static func deleteCopyConfirm(_ copy: SavedCopyRow) -> ConfirmText {
        ConfirmText(
            title: "Delete this saved copy?",
            body: "\(copy.title). This can't be undone. \(copy.why).",
            confirm: "Delete", openFolder: copy.shown?.path(percentEncoded: false))
    }

    // "2 files that aren't on GitHub (a.swift, b.swift). 1.2 GB"
    nonisolated package static func copyLine(_ copy: SavedCopyRow, size: UInt64?) -> String {
        guard copy.hasFolder, let size else { return copy.why }
        let text = Int64(clamping: size).formatted(.byteCount(style: .file))
        return "\(copy.why). \(text)"
    }

    nonisolated package static let removeClonesButton = "Remove"

    nonisolated package static let autoFixHint =
        "Fixes or answers new review comments, pushes the fixes and posts the replies."

    nonisolated package static let resolveConflictsHint = "The merge waits until you push it."

    nonisolated package static let pushMergesHint =
        "Pushes without asking, unless something requires attention."

    nonisolated package static let fixCIHint = "Pushes a fix or re-runs the failed jobs."

    nonisolated package static let signedCommitsHint =
        "GitHub signs each commit and shows it as Verified. No signing key needed."

    nonisolated package static let aiCoAuthorHint =
        "Adds a Co-Authored-By line with the model to each commit Bifrost pushes."

    nonisolated package static let workflowScopeHint =
        "Your GitHub login can't push changes to workflow files, so a merge or fix that touches "
        + "one will fail. Run gh auth refresh -h github.com -s workflow in a terminal to allow it."

    // The hint under a row that asks first: its own hint, and the warning about the workflow scope
    // while the setting is on and the gh login has no workflow scope.
    nonisolated package static func hint(
        _ setting: Confirmed, _ own: String?, isOn: Bool, workflowScopeMissing: Bool
    ) -> String? {
        guard isOn && workflowScopeMissing && setting.pushesChanges else { return own }
        return [own, workflowScopeHint].compactMap { $0 }.joined(separator: "\n\n")
    }

    nonisolated package static let ignoreFieldLabel = "New repository to ignore"
    nonisolated package static let ignorePlaceholder = "owner/repo or owner/*"
    // The ID of the draft of the field of the ignore list.
    nonisolated package static let ignoreDraftID = 2

    nonisolated package static let foldersHint =
        "Huginn can read these as well as the folders of your build tools. Known places that "
        + "hold logins stay closed."
    nonisolated package static let folderFieldLabel = "New folder Huginn can read"
    nonisolated package static let folderPlaceholder = "~/.foo"
    // The ID of the draft of the field of the folders.
    nonisolated package static let folderDraftID = 3

    // The row comes and goes, so it isn't in ReviewsSettingsRow.
    nonisolated package static let explainLabel = "Explain without asking"
    nonisolated package static let explainHint =
        "In these repositories, Explain shares the code you select with "
        + "\(AIProvider.current.program) without asking first."
    nonisolated static let explainRow = SettingsRowID(.reviews, "explain")

    nonisolated package static func minutesText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) minutes" }
        let hours = minutes / 60
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    nonisolated package static func pollText(_ minutes: Int) -> String {
        minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    static let pauseChoices = Settings.reviewsPauseChoices.map { RowChoice($0, minutesText($0)) }
    static let pollChoices = Settings.reviewsPollChoices.map { RowChoice($0, pollText($0)) }
    static let modelChoices = NewSessionRules.modelOptions().map { RowChoice($0.value, $0.label) }

    // MARK: - The changes

    // Change a setting whose turn-on asks first. A turn-on saves only after the user confirms. A
    // Cancel, or no confirm dialog, saves nothing. A turn-off, and a value that does not change,
    // save at once. After a confirmed turn-on of an automatic setting saves, the Reviews services
    // get the consent (ReviewsLinks.confirmed). The result is true when the change saved.
    @discardableResult
    package func change(_ setting: Confirmed, to on: Bool) async -> Bool {
        let turnOn = on && !model.store.settings[keyPath: setting.setting]
        if turnOn {
            guard let confirm = model.links.confirm else { return false }
            // The confirm opens at once with the last answer that Bifrost knows, because a read
            // of gh can take as long as its time limit. The read runs on, and the hint under the
            // row follows its answer.
            if setting.pushesChanges {
                let read = model.links.reviews.readScopes
                Task { await read() }
            }
            let text = setting.confirm(
                workflowScopeMissing: model.links.reviews.workflowScopeMissing())
            guard await confirm(text) else { return false }
        }
        let path = setting.setting
        let saved = await model.save(setting.row.row) { $0[keyPath: path] = on }.value
        if saved && turnOn, case .automatic(let work) = setting {
            model.links.reviews.confirmed(work)
        }
        return saved
    }

    // Remove all clones: ask first, then delete the clones. A Cancel, or no confirm dialog,
    // deletes nothing. A failure shows on the row. The result is true when the clones went.
    @discardableResult
    package func removeClones() async -> Bool {
        guard let confirm = model.links.confirm, await confirm(Self.removeClonesConfirm) else {
            return false
        }
        let links = model.links.reviews
        if let failure = await links.removeClones() {
            model.refuse(
                ReviewsSettingsRow.removeClones.row, reason: failure,
                folders: links.damagedClones())
            return false
        }
        model.closeError(ReviewsSettingsRow.removeClones.row)
        return true
    }

    // Delete a saved copy: ask first. A failure shows on the row. The result is true when it went.
    @discardableResult
    package func deleteCopy(_ copy: SavedCopyRow) async -> Bool {
        let row = ReviewsSettingsRow.savedCopies.row
        guard let confirm = model.links.confirm, await confirm(Self.deleteCopyConfirm(copy)) else {
            return false
        }
        if let failure = await model.links.reviews.copies.delete(copy.id) {
            model.refuse(row, reason: failure)
            return false
        }
        model.closeError(row)
        return true
    }

    // MARK: - Ticket edits

    // The Daily update block of now, which holds the board and the ticket edits. No block gives
    // the defaults.
    package var daily: DailySettings { model.store.settings.dailyUpdate ?? .defaults }

    package func isTicked(_ field: BoardField) -> Bool {
        daily.ticketEdits.fields.contains(field)
    }

    // The choices of a field's write tool picker: the tools of the connection for the changes.
    package func toolChoices(for field: BoardField) -> [RowChoice<String>] {
        ReviewsRows.toolChoices(
            model.dailyUpdate.inventory, daily.changesServer, saved: daily.ticketEdits.tools[field])
    }

    // Read the servers, so the pickers list the board's tools. It's the read of Settings > Daily
    // update, with the same state, so its result and its failure show in both sections.
    package func findServers() async {
        await DailyUpdateSection(model: model).findServers()
    }

    // Tick or untick a field. nil: refused.
    @discardableResult
    package func set(field: BoardField, on: Bool) -> Task<Bool, Never>? {
        commitTicketEdits { edits in
            if on { edits.fields.insert(field) } else { edits.fields.remove(field) }
        }
    }

    // Pick a field's write tool, or "" for none. nil: refused.
    @discardableResult
    package func choose(tool: String, for field: BoardField) -> Task<Bool, Never>? {
        // The note says that the board has no write tool, which isn't so any more.
        if !tool.isEmpty { model.dailyUpdate.sourceNote = nil }
        return commitTicketEdits { $0.tools[field] = tool.isEmpty ? nil : tool }
    }

    // Check the change on the block of now as the Daily update section does, then save it on the
    // newest settings. A refused change, such as a tool that isn't the board's, shows its reason
    // on the row and saves nothing.
    private func commitTicketEdits(
        _ edit: @escaping (inout TicketEdits) -> Void
    ) -> Task<Bool, Never>? {
        let row = ReviewsSettingsRow.ticketEdits.row
        var next = daily
        edit(&next.ticketEdits)
        if let reason = DailyUpdateRows.reason(next) {
            model.refuse(row, reason: reason)
            return nil
        }
        return model.save(row) { settings in
            DailyUpdateSection.change(&settings) { edit(&$0.ticketEdits) }
        }
    }

    // The user changed the text of the field of the ignore list.
    package func editIgnore(_ text: String) {
        model.editDraft(
            Self.ignoreDraftID, row: ReviewsSettingsRow.ignore.row, text: text,
            save: Self.ignoreSave(model))
    }

    // Enter or Add: save the text of the field now. nil: the field has nothing to save, its save
    // runs, or the entry is refused before a save starts (SettingsModel.saveDraft(_:)).
    @discardableResult
    package func addIgnore() -> Task<Bool, Never>? {
        model.saveDraft(Self.ignoreDraftID)
    }

    @discardableResult
    package func removeIgnore(_ entry: String) -> Task<Bool, Never> {
        model.save(ReviewsSettingsRow.ignore.row) { $0.reviewsIgnore.removeAll { $0 == entry } }
    }

    // What the text of the field saves: the entry in its clean form at the end of the list, or
    // the reason of IgnoreRule.refusal for the list of now. When an earlier save gave the newest
    // list the entry, or filled it, the check of the settings refuses the edit.
    package static func ignoreSave(_ model: SettingsModel) -> (String) -> TextSave {
        { [store = model.store] text in
            let list = store.settings.reviewsIgnore.compactMap(IgnoreEntry.init)
            if let reason = IgnoreRule.refusal(text, list: list) { return .refused(reason) }
            guard let entry = IgnoreEntry(text) else { return .refused(IgnoreRule.badEntry) }
            return .edit { $0.reviewsIgnore.append(entry.text) }
        }
    }

    // The repositories where Explain doesn't ask. Empty while Explain is off.
    package var explained: [RepoName] {
        model.links.reviews.explain.always()
    }

    package func removeExplained(_ repo: RepoName) {
        model.links.reviews.explain.remove(repo)
    }

    // The user changed the text of the field of the folders.
    package func editFolder(_ text: String) {
        model.editDraft(
            Self.folderDraftID, row: ReviewsSettingsRow.folders.row, text: text,
            save: Self.folderSave(model))
    }

    // Enter or Add, as for the ignore list.
    @discardableResult
    package func addFolder() -> Task<Bool, Never>? {
        model.saveDraft(Self.folderDraftID)
    }

    @discardableResult
    package func removeFolder(_ entry: String) -> Task<Bool, Never> {
        model.save(ReviewsSettingsRow.folders.row) { $0.reviewsFolders.removeAll { $0 == entry } }
    }

    // What the text of the field saves: the folder at the end of the list, or why it can't be
    // opened. It looks at where the path leads, so a link to a closed place is refused here too.
    package static func folderSave(_ model: SettingsModel) -> (String) -> TextSave {
        { [store = model.store, home = model.links.reviews.userHome] text in
            guard let home = home().flatMap({ RealPath.of($0.path(percentEncoded: false)) }) else {
                return .refused(AddedFolder.notNow)
            }
            switch AddedFolder.entry(
                text, list: store.settings.reviewsFolders, home: home, realPath: RealPath.of)
            {
            case .success(let entry): return .edit { $0.reviewsFolders.append(entry) }
            case .failure(let refusal): return .refused(refusal.message)
            }
        }
    }

    // MARK: - The view

    // One row of the section, as its page and a search result show it.
    @ViewBuilder
    func rowView(_ row: SettingsRow) -> some View {
        let style = PanelStyle(model)
        switch row {
        case .reviews(let row): rowView(row, style)
        case .explain: explainRow(style)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func rowView(_ row: ReviewsSettingsRow, _ style: PanelStyle) -> some View {
        let settings = model.store.settings
        switch row {
        case .watch: confirmedRow(.watch, hint: nil, style)
        case .autoFix: confirmedRow(.automatic(.autoFix), hint: Self.autoFixHint, style)
        case .resolveConflicts:
            confirmedRow(
                .automatic(.resolveConflicts), hint: Self.resolveConflictsHint, style)
        case .pushMerges:
            confirmedRow(.automatic(.pushMerges), hint: Self.pushMergesHint, style)
        case .fixCI: confirmedRow(.automatic(.fixCI), hint: Self.fixCIHint, style)
        case .signedCommits:
            checkRow(row, hint: Self.signedCommitsHint, \.reviewsSignedCommits)
        case .aiCoAuthor: checkRow(row, hint: Self.aiCoAuthorHint, \.reviewsAICoAuthor)
        case .button: checkRow(row, hint: nil, \.reviewsButtonOpensWindow)
        case .teamRequests: checkRow(row, hint: nil, \.reviewsTeamRequests)
        case .maxSessions:
            NumberRow(
                model: model, row: row.row, label: row.rawValue,
                value: settings.reviewsMaxSessions, range: Settings.reviewsMaxSessionsRange,
                unit: "sessions"
            ) { $0.reviewsMaxSessions = $1 }
        case .pauseTime:
            selectRow(row, settings.reviewsPauseMinutes, Self.pauseChoices) {
                $0.reviewsPauseMinutes = $1
            }
        case .pollInterval:
            selectRow(row, settings.reviewsPollMinutes, Self.pollChoices) {
                $0.reviewsPollMinutes = $1
            }
        case .requestModel:
            selectRow(row, settings.reviewsRequestModel, Self.modelChoices) {
                $0.reviewsRequestModel = $1
            }
        case .reviewModel:
            selectRow(row, settings.reviewsReviewModel, Self.modelChoices) {
                $0.reviewsReviewModel = $1
            }
        case .ticketEdits: ticketEditsRow(style)
        case .folders: foldersRow(settings.reviewsFolders, style)
        case .ignore: ignoreRow(settings.reviewsIgnore, style)
        case .savedCopies: ClonesRows(section: self, style: style)
        // Saved copies draws them too, as removing the clones changes all three.
        case .identity, .removeClones: EmptyView()
        }
    }

    // A switch whose turn-on asks first. It shows the saved value until the change saves.
    // With no confirm dialog, one that's off cannot turn on.
    private func confirmedRow(_ setting: Confirmed, hint: String?, _ style: PanelStyle)
        -> some View
    {
        let isOn = model.store.settings[keyPath: setting.setting]
        let label = setting.row.rawValue
        let shownHint = Self.hint(
            setting, hint, isOn: isOn,
            workflowScopeMissing: model.links.reviews.workflowScopeMissing())
        return SettingRow(model: model, row: setting.row.row, label: label, hint: shownHint) {
            SettingsSwitch(label: label, isOn: isOn) { value in
                Task { await change(setting, to: value) }
            }
            .disabled(!isOn && model.links.confirm == nil)
        }
    }

    private func checkRow(
        _ row: ReviewsSettingsRow, hint: String?, _ setting: WritableKeyPath<Settings, Bool>
    ) -> some View {
        CheckRow(
            model: model, row: row.row, label: row.rawValue, hint: hint,
            isOn: model.store.settings[keyPath: setting], set: { $0[keyPath: setting] = $1 })
    }

    private func selectRow<Value: Hashable>(
        _ row: ReviewsSettingsRow, _ value: Value, _ choices: [RowChoice<Value>],
        set: @escaping (inout Settings, Value) -> Void
    ) -> some View {
        SelectRow(
            model: model, row: row.row, label: row.rawValue, value: value, choices: choices
        ) { [model] choice in
            model.save(row.row) { set(&$0, choice) }
        }
    }

    // The row of Ticket edits: Find servers at the right of the label, then under the hint one
    // line for each field, with its check box at the left and its write tool picker at the right.
    // While a read runs the button is off and the reading line shows, and a failed read shows its
    // reason until the next read.
    private func ticketEditsRow(_ style: PanelStyle) -> some View {
        let row = ReviewsSettingsRow.ticketEdits
        let read = model.dailyUpdate
        return SettingRow(
            model: model, row: row.row, label: row.rawValue, hint: ReviewsRows.ticketEditsHint
        ) {
            Button(DailyUpdateRows.findServersButton) { Task { await findServers() } }
                .buttonStyle(SettingsLook.button(style))
                .disabled(read.reading)
        } detail: {
            if read.reading {
                Text(DailyUpdateRows.readingLine)
                    .foregroundStyle(SettingsLook.second)
                    .pageSides(style)
                    .padding(.bottom, style.points(4))
            }
            ErrorLine(model: model, message: read.readError) { read.readError = nil }
            VStack(alignment: .leading, spacing: style.points(4)) {
                ForEach(BoardField.allCases, id: \.self) { field in
                    ticketFieldLine(field, style)
                }
            }
            .pageSides(style)
            .padding(.bottom, style.points(8))
        }
    }

    private func ticketFieldLine(_ field: BoardField, _ style: PanelStyle) -> some View {
        let on = isTicked(field)
        let tool = daily.ticketEdits.tools[field] ?? ""
        return HStack(spacing: style.points(8)) {
            Toggle(isOn: Binding(get: { on }, set: { set(field: field, on: $0) })) {
                Text(ReviewsRows.label(field))
            }
            .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
            .fixedSize()
            Spacer(minLength: 0)
            Text(ReviewsRows.writeToolLabel).foregroundStyle(SettingsLook.second).fixedSize()
            SettingsMenu(
                style: style, label: ReviewsRows.writeToolLabel, value: tool,
                choices: toolChoices(for: field), choose: { choose(tool: $0, for: field) }
            )
            .disabled(model.isSaving)
        }
    }

    // The row of the ignore list: the field with Add at the right of the label, then the entries
    // under it, each with its Remove button. The field and Add are off while the close waits, and
    // Add is off when the list is full.
    private func ignoreRow(_ list: [String], _ style: PanelStyle) -> some View {
        let row = ReviewsSettingsRow.ignore
        let full = list.count >= SettingsText.maxReviewsIgnore
        return SettingRow(model: model, row: row.row, label: row.rawValue) {
            SettingsTextField(
                style: style, width: 176, text: { model.draftText(Self.ignoreDraftID) },
                label: Self.ignoreFieldLabel, placeholder: Self.ignorePlaceholder,
                isWrong: model.error(of: row.row) != nil, enabled: !model.isSaving,
                onChange: { editIgnore($0) }, onEnter: { addIgnore() },
                onEscape: { !$0 && model.giveUpDraft(Self.ignoreDraftID) })
            Button("Add") { addIgnore() }
                .buttonStyle(SettingsLook.button(style))
                .disabled(model.isSaving || full)
        } detail: {
            ForEach(list, id: \.self) { entry in
                listEntry(entry, style) { removeIgnore(entry) }
            }
        }
    }

    // The row of the folders that rounds may read, laid out like the ignore list.
    private func foldersRow(_ list: [String], _ style: PanelStyle) -> some View {
        let row = ReviewsSettingsRow.folders
        return SettingRow(
            model: model, row: row.row, label: row.rawValue, hint: Self.foldersHint
        ) {
            SettingsTextField(
                style: style, width: 176, text: { model.draftText(Self.folderDraftID) },
                label: Self.folderFieldLabel, placeholder: Self.folderPlaceholder,
                isWrong: model.error(of: row.row) != nil, enabled: !model.isSaving,
                onChange: { editFolder($0) }, onEnter: { addFolder() },
                onEscape: { !$0 && model.giveUpDraft(Self.folderDraftID) })
            Button("Add") { addFolder() }
                .buttonStyle(SettingsLook.button(style))
                .disabled(model.isSaving || list.count >= AddedFolder.maxEntries)
        } detail: {
            ForEach(list, id: \.self) { entry in
                listEntry(entry, style) { removeFolder(entry) }
            }
        }
    }

    @ViewBuilder
    private func explainRow(_ style: PanelStyle) -> some View {
        let list = explained
        if !list.isEmpty {
            SettingRow(
                model: model, row: Self.explainRow, label: Self.explainLabel,
                hint: Self.explainHint
            ) {
            } detail: {
                ForEach(list, id: \.self) { repo in
                    listEntry(repo.description, style) { removeExplained(repo) }
                }
            }
        }
    }

    // One entry of a list with its Remove button.
    private func listEntry(
        _ entry: String, _ style: PanelStyle, remove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: style.points(4)) {
            Text(entry)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            SettingsIconButton(
                style: style, icon: .x, label: "Remove", spoken: "Remove \(entry)", action: remove)
        }
        .pageSides(style)
        .frame(minHeight: style.points(SettingsLook.keyRow))
        .rowShape(style)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry)
    }
}

// The rows of Git identity, Saved copies and Remove all clones. They're one view, because removing
// the clones can add a saved copy and leaves fewer to say an identity of. Each button asks first,
// and is off while its confirm or its work runs.
private struct ClonesRows: View {
    let section: ReviewsSection
    let style: PanelStyle
    @State private var copies: [SavedCopyRow] = []
    @State private var known = true
    // nil until the first read.
    @State private var identities: [RepoName: String]?
    @State private var sizes: [String: UInt64] = [:]
    @State private var busy = false

    private var links: SavedCopiesLinks { section.model.links.reviews.copies }

    var body: some View {
        identity
            .task(id: section.model.opens) { await read() }
        savedCopies
        let row = ReviewsSettingsRow.removeClones
        SettingRow(
            model: section.model, row: row.row, label: row.rawValue,
            hint: ReviewsSection.removeClonesHint
        ) {
            Button(ReviewsSection.removeClonesButton) {
                run { await section.removeClones() }
            }
            .buttonStyle(SettingsLook.button(style))
            .disabled(busy || section.model.links.confirm == nil)
        }
    }

    // One identity stands at the right, as most people have only one. When they differ, each has a
    // line with its clones.
    private var identity: some View {
        let row = ReviewsSettingsRow.identity
        let lines = identities.map(ReviewsSection.identityLines) ?? []
        return SettingRow(model: section.model, row: row.row, label: row.rawValue) {
            if !known {
                Text("Not available").foregroundStyle(SettingsLook.second)
            } else if lines.count == 1 {
                Text(lines[0].who).foregroundStyle(SettingsLook.second).textSelection(.enabled)
            } else if identities?.isEmpty == true {
                Text("No copies").foregroundStyle(SettingsLook.second)
            }
        } detail: {
            if lines.count > 1 {
                ForEach(lines, id: \.who) { line in
                    VStack(alignment: .leading, spacing: style.points(2)) {
                        Text(line.who).textSelection(.enabled)
                        Text(line.repos).noteText(style)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pageSides(style)
                    .padding(.vertical, style.points(6))
                    .rowShape(style)
                }
            }
        }
    }

    private var savedCopies: some View {
        let row = ReviewsSettingsRow.savedCopies
        return SettingRow(
            model: section.model, row: row.row, label: row.rawValue,
            hint: ReviewsSection.savedCopiesHint
        ) {
            if copies.isEmpty {
                Text(known ? "None" : "Not available").foregroundStyle(SettingsLook.second)
            }
        } detail: {
            ForEach(copies) { line($0) }
        }
    }

    private func line(_ copy: SavedCopyRow) -> some View {
        HStack(spacing: style.points(8)) {
            VStack(alignment: .leading, spacing: style.points(2)) {
                Text(copy.title)
                Text(ReviewsSection.copyLine(copy, size: sizes[copy.id]))
                    .noteText(style)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let folder = copy.shown {
                Button("Show in Finder") { links.show(folder) }
                    .buttonStyle(SettingsLook.button(style))
                    .accessibilityLabel("Show \(copy.title) in Finder")
            }
            Button("Delete") {
                run { await section.deleteCopy(copy) }
            }
            .buttonStyle(SettingsLook.button(style))
            .disabled(busy || section.model.links.confirm == nil)
            .accessibilityLabel("Delete the saved copy of \(copy.title)")
        }
        .pageSides(style)
        .padding(.vertical, style.points(6))
        .rowShape(style)
    }

    private func run(_ work: @escaping @MainActor () async -> Bool) {
        busy = true
        Task {
            _ = await work()
            busy = false
            await read()
        }
    }

    // The sizes come after the list, as a big copy takes a while to add up.
    private func read() async {
        let list = await links.list()
        known = list != nil
        copies = list ?? []
        identities = await section.model.links.reviews.identities()
        for copy in copies where sizes[copy.id] == nil && copy.hasFolder {
            guard !Task.isCancelled else { return }
            sizes[copy.id] = await links.size(copy.id)
        }
    }
}
