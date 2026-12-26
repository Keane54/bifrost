// What the pages of Settings ask about a row: whether it's there, what it needs, whether
// it was changed, and what's wrong with it.
import BifrostKeyboard
import BifrostLayout
import BifrostLive

extension SettingsModel {
    // Slack and the modules need the module host, and Explain without asking a repository.
    package func exists(_ row: SettingsRow) -> Bool {
        switch row {
        case .modules: links.modules.available()
        case .explain: !ReviewsSection(model: self).explained.isEmpty
        default: true
        }
    }

    // The pages that have something to show. Modules also says why there's no module host.
    package func has(_ page: SettingsPage) -> Bool {
        page == .modules && modulesProblem != nil
            || SettingsTable.rows(page).contains(where: exists)
    }

    package var modulesProblem: String? {
        links.modules.available() ? nil : links.modules.hostProblem()
    }

    package func unmet(_ row: SettingsRow) -> SettingsNeed? {
        row.unmet(store.settings, layout: links.layoutMode())
    }

    // What the row's default is, once it has another value. A row that can't do anything yet has
    // no change to speak of, as its value doesn't count: many files have a value there that was
    // the default once and that nobody chose.
    package func change(of row: SettingsRow) -> SettingsRowValue? {
        guard unmet(row) == nil, let value = row.value, !value.isDefault(store.settings) else {
            return nil
        }
        return value
    }

    // Changed settings, in the order of the pages, for the list at the foot of the
    // sidebar. A row that can't do anything yet is left out, as in change(of:). kept: the rows that
    // stay in the list, also once they're back on their default.
    package func changes(keeping kept: Set<SettingsEntry.Lead> = []) -> [SettingsEntry] {
        let settings = store.settings
        let keys = KeyChanges(stored: settings.keys)
        return entries.filter { entry in
            if kept.contains(entry.lead) { return true }
            guard let target = entry.target, let row = target.row else { return false }
            if row == .keys {
                return KeyTable.line(target.item)?.slots.contains { keys[$0] != nil } ?? false
            }
            return target.item == nil && isChanged(row)
        }
    }

    // A row with its mark. The keys have one on each of their lines instead.
    package func isChanged(_ row: SettingsRow) -> Bool {
        guard row != .keys, unmet(row) == nil else { return false }
        // The window keeps its layout itself.
        if row == .general(.layoutMode) { return links.layoutMode() != .panels }
        return row.isChanged(store.settings)
    }

    // Why the last save of the row failed, or nil.
    package func problem(of row: SettingsRow) -> String? {
        row.ids.lazy.compactMap { self.error(of: $0) }.first
    }

    // Go to the first row whose text or save was refused, in the order of the pages.
    func revealProblem() {
        let rows = SettingsPage.allCases.lazy.flatMap(SettingsTable.rows)
        guard let row = rows.first(where: { problem(of: $0) != nil }) else { return }
        // A module's cap is folded under the module, and its field has the module's ID.
        let hasCaps = row == .modules(.installed) || row == .modules(.developerMode)
        let item = hasCaps ? row.ids.compactMap(refusedField).first : nil
        navigator.reveal(row, item: item)
    }

    // A module's permissions and jobs are folded under it, and what a link was after may be there.
    // A key such as Select row 4 is folded into its run.
    func unfold(_ target: SettingsTarget) {
        guard let id = target.item else { return }
        switch target.row {
        case .modules: modules.openRows.insert(id)
        case .keys: if let run = KeyTable.run(of: id) { openRuns.insert(run) }
        default: break
        }
    }

    // Go where a search result leads. What's elsewhere opens in the main window, and the results
    // stay for when you come back.
    package func follow(_ entry: SettingsEntry) {
        switch entry.lead {
        case .setting(let target): navigator.follow(target)
        case .elsewhere(let place): links.openPanel(place.panel)
        }
    }

    // What the search of the window looks at: every row that's there, and the keys, commands,
    // skills and modules of now.
    package var entries: [SettingsEntry] {
        let modules = links.modules
        let words = " module permission permissions update remove allow"
        let installed = modules.installed().map {
            SettingsEntries.Item(id: $0.id, name: $0.name, words: $0.id + words)
        }
        let loaded = modules.rows().map {
            SettingsEntries.Item(id: $0.id, name: $0.name, words: $0.id + words)
        }
        let skills = (live.skillsStatus?.skills ?? []).map {
            SettingsEntries.Item(id: $0.name, name: "/\($0.name)", details: $0.description)
        }
        return SettingsEntries.all(
            store.settings, live: live.words(.live), skillWords: live.words(.skills),
            skills: skills, modules: installed, loaded: loaded, shows: exists)
    }
}
