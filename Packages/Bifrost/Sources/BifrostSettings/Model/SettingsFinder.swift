// The search of Settings (docs/behaviour/settings.md, "Finding a setting"). It looks at the
// name of each page and row, the line under it, its choices and other words for it, at each key,
// slash command, skill and module, and at a few things that people look for here and that live
// elsewhere. The results of one place stay together, the best place first. The rules are pure, and
// SettingsEntries builds what it looks at.
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout

// A place in Settings that a link or a result leads to.
package struct SettingsTarget: Hashable, Sendable {
    package var page: SettingsPage
    package var row: SettingsRow?
    // One thing inside the row: the ID of a line of keys, a slash command, a skill or a module.
    package var item: String?

    package init(_ page: SettingsPage) { self.page = page }

    package init(_ row: SettingsRow, item: String? = nil) {
        page = SettingsTable.page(of: row)
        self.row = row
        self.item = item
    }
}

// What isn't a setting and is looked for here all the same. Each has a panel of its own.
package enum ElsewhereInBifrost: Sendable, CaseIterable {
    case eventLog, performance, overviewSettings, usage

    package var panel: PanelID {
        switch self {
        case .eventLog: .eventLog
        case .performance: .performance
        case .overviewSettings: .overviewSettings(1)
        case .usage: .usageHud
        }
    }

    package var name: String {
        switch self {
        case .eventLog: "Event log"
        case .performance: "Performance"
        case .overviewSettings: "Overview settings"
        case .usage: "Usage HUD"
        }
    }

    package var hint: String {
        switch self {
        case .eventLog: "What went wrong, and when."
        case .performance: "Memory, processor and disk."
        case .overviewSettings: "Also in the menu of each Overview's panel."
        case .usage: "What your plan has left."
        }
    }

    package var words: String {
        switch self {
        case .eventLog:
            "error errors history log logs failed failures problem debug diagnostics why happened"
        case .performance: "slow memory cpu ram health fan battery storage processes"
        case .overviewSettings: "columns overview table filter sort tabs"
        case .usage: "usage limit credits spend quota"
        }
    }
}

// One thing that the search can find.
package struct SettingsEntry: Sendable, Equatable {
    package enum Lead: Sendable, Hashable {
        case setting(SettingsTarget)
        case elsewhere(ElsewhereInBifrost)
    }

    package var lead: Lead
    package var name: String
    // Where it lives, for example "Pull requests › Huginn". Empty for a page.
    package var place: String
    // Other words for it.
    package var words: String
    // The line under it and its choices.
    package var details: String
    // The words of the page and the group around it, which only help to tell two rows apart.
    package var around: String
    // The keys of a line of the Keyboard page, which is found by each of them too.
    package var keys: [KeyBinding]

    package init(
        _ lead: Lead, name: String, place: String = "", words: String = "", details: String = "",
        around: String = "", keys: [KeyBinding] = []
    ) {
        self.lead = lead
        self.name = name
        self.place = place
        self.words = words
        self.details = details
        self.around = around
        self.keys = keys
    }

    // The place in Settings, or nil for what's elsewhere.
    package var target: SettingsTarget? {
        if case .setting(let target) = lead { target } else { nil }
    }
}

package enum SettingsFinder {
    // What a word of the query counts when it's in the name, in the other words or in the rest.
    private static let nameWeight = 10.0, wordWeight = 8.0, restWeight = 4.0
    // Less than this is a word that hardly fits, such as one letter wrong in a hint.
    private static let least = 2.4
    // Results that fit much worse than the best one would only be in the way.
    private static let cut = 0.45

    // Words that only hold a question together, as in "why isn't it fixing my CI". They count when
    // there's nothing else in the query.
    private static let soft: Set<String> = Set(
        ("why isnt isn it its the a an to is are do does doesnt don dont i im me my how where can "
            + "cant could what which when make made let get want need stop add of for in on with "
            + "not no change set setting settings turn bifrost and or be so that this from them "
            + "they you your please").split(separator: " ").map(String.init))

    // What matches the query, the best first, or nil for a query with nothing in it. A query that
    // can only be a key, such as "cmd shift t" or "⌘L", finds the keys. One plain word such as
    // "space" may be the key or the thing, so there the things come first.
    package static func results(_ query: String, in entries: [SettingsEntry]) -> [SettingsEntry]? {
        guard !query.trimmed().isEmpty else { return nil }
        let keys = entries.filter { $0.keys.contains { SettingsSearch.keyMatches($0, query) } }
        let isOneWord = query.trimmed().allSatisfy(\.isLetter)
        if !keys.isEmpty, !isOneWord { return byPlace(keys) }
        let found = ranked(words(query), entries)
        return byPlace(found + keys.filter { !found.contains($0) })
    }

    // The best result says which place comes first, and the rest of that place follows it.
    private static func byPlace(_ results: [SettingsEntry]) -> [SettingsEntry] {
        var places: [String] = []
        for result in results where !places.contains(result.place) { places.append(result.place) }
        let byPlace = Dictionary(grouping: results, by: \.place)
        return places.flatMap { byPlace[$0] ?? [] }
    }

    package static func noMatchText(_ query: String) -> String {
        "No settings match \"\(query.trimmed())\"."
    }

    // What a screen reader hears, or nothing with no search.
    package static func countText(_ results: [SettingsEntry]?, _ query: String) -> String {
        guard let results else { return "" }
        if results.isEmpty { return noMatchText(query) }
        return results.count == 1 ? "1 result." : "\(results.count) results."
    }

    // The button at the foot of the sidebar, and its tooltip.
    package static func changesText(_ count: Int) -> String { "\(count) changed" }
    package static let changesHelp = "Changed settings"

    // The title over the results of a search.
    package static func titleText(_ count: Int) -> String {
        count == 0 ? "No results" : count == 1 ? "1 result" : "\(count) results"
    }

    package static let noChangesText = "No changed settings"

    private struct Ranked {
        var index: Int
        var score: Double
        // How many words of the query fit.
        var fits: Int
    }

    // Every word has to fit. When nothing has them all, what fits the most of them is the next best
    // thing, so one word too many doesn't empty the list.
    private static func ranked(_ query: [String], _ entries: [SettingsEntry]) -> [SettingsEntry] {
        let hard = query.filter { !soft.contains($0) }
        let query = hard.isEmpty ? query : hard
        guard !query.isEmpty else { return [] }
        let all = entries.enumerated().map { index, entry in
            let (name, others) = (words(entry.name), words(entry.words))
            let rest = words(entry.details) + words(entry.around)
            var ranked = Ranked(index: index, score: 0, fits: 0)
            for word in query {
                let best = max(
                    fit(word, name) * nameWeight, fit(word, others) * wordWeight,
                    fit(word, rest) * restWeight)
                if best >= least { ranked.fits += 1 }
                ranked.score += best
            }
            // There are many keys, and a setting with the same word is more often what's meant.
            if !entry.keys.isEmpty { ranked.score *= 0.8 }
            return ranked
        }
        guard let most = all.map(\.fits).max(), most > 0 else { return [] }
        let found = all.filter { $0.fits == most }
        let top = found.map(\.score).max() ?? 0
        return found.filter { $0.score >= top * cut }
            .sorted { ($1.score, $0.index) < ($0.score, $1.index) }
            .map { entries[$0.index] }
    }

    // How well the word fits the best of the words, from 0 to 1.
    private static func fit(_ word: String, _ list: [String]) -> Double {
        let root = stem(word)
        var best = 0.0
        for other in list {
            if other == word { return 1 }
            if root.count > 1, root == stem(other) {
                best = max(best, 0.92)
            } else if word.count > 1, other.hasPrefix(word) {
                best = max(best, 0.75)
            } else if isNear(word, other) {
                best = max(best, 0.4)
            } else if word.count > 3, other.contains(word) {
                best = max(best, 0.3)
            }
        }
        return best
    }

    // The word without its ending, so "notifications" finds a notification.
    private static func stem(_ word: String) -> String {
        guard word.count > 4 else { return word }
        for end in ["ies", "ied"] where word.hasSuffix(end) {
            return String(word.dropLast(3)) + "y"
        }
        for end in ["ings", "ing", "ed", "es", "s", "er"] where word.hasSuffix(end) {
            return String(word.dropLast(end.count))
        }
        return word
    }

    // One letter too many, one too few, a wrong one, or two the wrong way round.
    private static func isNear(_ a: String, _ b: String) -> Bool {
        guard a.count > 4, abs(a.count - b.count) < 2 else { return false }
        let same = zip(a, b).prefix { $0 == $1 }.count
        let (x, y) = (Array(a.dropFirst(same)), Array(b.dropFirst(same)))
        if x.dropFirst() == y[...] || x[...] == y.dropFirst() || x.dropFirst() == y.dropFirst() {
            return true
        }
        return x.count > 1 && y.count > 1 && x[0] == y[1] && x[1] == y[0]
            && x.dropFirst(2) == y.dropFirst(2)
    }

    // The words of a text in lower case. A word keeps what's inside it, as in "co-author" or
    // "owner/repo", and loses the marks around it, so "/compact" is found as "compact".
    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .filter { $0 != "'" && $0 != "\u{2019}" }
            .split { !$0.isLetter && !$0.isNumber && !"#~@/.+-".contains($0) }
            .map { part in
                var word = part.drop { "./-".contains($0) }
                while let last = word.last, ".-".contains(last) { word.removeLast() }
                return String(word)
            }
            .filter { !$0.isEmpty }
    }
}

// MARK: - What the search looks at

@MainActor
package enum SettingsEntries {
    // A thing inside a row that has a name of its own.
    package struct Item: Sendable, Equatable {
        package var id: String
        package var name: String
        package var words: String
        package var details: String

        package init(id: String, name: String, words: String = "", details: String = "") {
            self.id = id
            self.name = name
            self.words = words
            self.details = details
        }
    }

    // shows: the rows that are there now, as Slack needs a module host and Explain a repository.
    // live and skillWords are the words of the two plugins as they stand. loaded has the modules
    // that Developer mode loaded from a folder.
    package static func all(
        _ settings: Settings, live: [String] = [], skillWords: [String] = [],
        skills: [Item] = [], modules: [Item] = [], loaded: [Item] = [],
        shows: (SettingsRow) -> Bool = { _ in true }
    ) -> [SettingsEntry] {
        let pages = SettingsPage.allCases.flatMap { page -> [SettingsEntry] in
            let rows = SettingsTable.rows(page).filter(shows)
            guard !rows.isEmpty else { return [] }
            let first = SettingsEntry(
                .setting(SettingsTarget(page)), name: page.title, words: page.words)
            return [first]
                + rows.flatMap { row in
                    var entry = SettingsEntry(
                        .setting(SettingsTarget(row)), name: row.name,
                        place: SettingsTable.path(of: row), words: row.words,
                        details: ([row.hint ?? ""] + row.choices).joined(separator: " "),
                        around: around(row))
                    switch row {
                    case .live: entry.details += " " + live.joined(separator: " ")
                    case .skills: entry.details += " " + skillWords.joined(separator: " ")
                    default: break
                    }
                    return [entry] + inside(
                        row, settings, skills: skills, modules: modules, loaded: loaded)
                }
        }
        return pages
            + ElsewhereInBifrost.allCases.map {
                SettingsEntry(
                    .elsewhere($0), name: $0.name, place: "Elsewhere in Bifrost",
                    words: $0.words, details: $0.hint)
            }
    }

    private static func around(_ row: SettingsRow) -> String {
        let page = SettingsTable.page(of: row)
        return [page.title, page.words, SettingsTable.group(of: row)?.title ?? ""]
            .joined(separator: " ")
    }

    private static func inside(
        _ row: SettingsRow, _ settings: Settings, skills: [Item], modules: [Item], loaded: [Item]
    ) -> [SettingsEntry] {
        let page = SettingsTable.page(of: row).title
        func entry(
            _ item: Item, in place: String? = nil, keys: [KeyBinding] = []
        ) -> SettingsEntry {
            SettingsEntry(
                .setting(SettingsTarget(row, item: item.id)), name: item.name,
                place: "\(page) › \(place ?? row.name)", words: item.words,
                details: item.details, around: around(row), keys: keys)
        }
        switch row {
        case .keys:
            let map = KeyMap(stored: settings.keys)
            return KeyTable.groups.flatMap { group in
                group.lines.map { line in
                    entry(
                        Item(id: line.id, name: line.label, words: words(line.slots[0].command)),
                        in: group.title, keys: line.slots.map { map[$0] })
                }
            }
        case .slash: return settings.slashCommands.map { entry(Item(id: $0, name: $0)) }
        case .skills: return skills.map { entry($0) }
        case .modules(.installed): return modules.map { entry($0) }
        case .modules(.developerMode) where settings.developerMode:
            return loaded.map { entry($0) }
        default: return []
        }
    }

    // Other words for what a key does. Most keys only need their name.
    private static func words(_ command: KeyCommand) -> String {
        switch command {
        case .open: "chat"
        case .sendMessage: "chat reply"
        case .interrupt: "cancel pause"
        case .stop: "end quit"
        case .delete: "remove"
        case .showInfo: "details"
        case .resume: "continue"
        case .openInTerminal: "shell"
        case .nextAlert: "attention question approval needs you"
        case .showAgents: "details subagents recent"
        case .dismiss: "clear recent activity"
        case .openProject: "editor code folder"
        case .setPriority: "order important"
        case .selectRow: "jump"
        case .settings: "preferences"
        case .eventLog: "errors history"
        case .usageHud: "limit spend"
        case .openReviewWindow: "pull requests reviews window"
        case .loadLayout, .saveLayout: "arrangement"
        case .dictation: "dictation voice speak microphone talk speech"
        default: ""
        }
    }
}
