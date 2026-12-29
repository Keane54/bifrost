// Where everything in Settings lives (docs/behaviour/settings.md, "Where each row lives"). The
// table is the one source of the sidebar, the search and the links, so a row that isn't in it
// can't be found and SettingsTableTests fails. The pages follow what somebody wants to do. The
// parts of the code (SettingsSection) are only where a row is drawn and saved.
import BifrostDailyUpdate
import BifrostLayout
import BifrostLook

// A page of Settings. The raw value is its ID, which the remembered page and the links use.
package enum SettingsPage: String, Sendable, CaseIterable {
    case general, appearance, alerts, keyboard
    case sessions, pullRequests = "pull-requests", dailyUpdate = "daily-update", connections
    case modules

    // The pages as the sidebar has them: Bifrost itself, what you do with it, then what you added.
    package static let groups: [[SettingsPage]] = [
        [.general, .appearance, .alerts, .keyboard],
        [.sessions, .pullRequests, .dailyUpdate, .connections],
        [.modules],
    ]

    package var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .alerts: "Alerts"
        case .keyboard: "Keyboard"
        case .sessions: "Sessions"
        case .pullRequests: "Pull requests"
        case .dailyUpdate: "Daily update"
        case .connections: "Connections"
        case .modules: "Modules"
        }
    }

    // The SF Symbol beside the title.
    package var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .alerts: "bell"
        case .keyboard: "keyboard"
        case .sessions: "terminal"
        case .pullRequests: "arrow.triangle.branch"
        case .dailyUpdate: "calendar"
        case .connections: "cable.connector"
        case .modules: "puzzlepiece.extension"
        }
    }

    // Other words for the page, which count a little for each of its rows too.
    package var words: String {
        switch self {
        case .general: "basics"
        case .appearance: "look theme design display"
        case .alerts: "notifications attention"
        case .keyboard: "keys shortcuts hotkeys bindings"
        case .sessions: "agents chats"
        case .pullRequests: "reviews github pr prs code review"
        case .dailyUpdate: "standup stand-up report summary status"
        case .connections: "mcp servers connect agents jobs access"
        case .modules: "plugins extensions add-ons addons"
        }
    }
}

// One row of Settings, whichever section draws it.
package enum SettingsRow: Hashable, Sendable {
    case general(GeneralRow)
    case reviews(ReviewsSettingsRow)
    case dailyUpdate(DailyUpdateRow)
    case connections(ConnectionsRow)
    case modules(ModulesRow)
    case updates(UpdatesRow)
    // The parts that are more than one row each: the list of slash commands, the key editor, the
    // two plugins, and the repositories where Explain doesn't ask.
    case slash, keys, live, skills, explain

    // Every row there is. A new case of a row list joins by itself, and the test then asks for its
    // place in the table.
    package static let all: [SettingsRow] =
        GeneralRow.allCases.map(SettingsRow.general)
        + [.slash, .keys]
        + ReviewsSettingsRow.allCases.map(SettingsRow.reviews) + [.explain]
        + DailyUpdateRow.allCases.map(SettingsRow.dailyUpdate)
        + ConnectionsRow.allCases.map(SettingsRow.connections)
        + [.live, .skills]
        + ModulesRow.allCases.map(SettingsRow.modules)
        + UpdatesRow.allCases.map(SettingsRow.updates)

    package var name: String {
        switch self {
        case .general(let row): row.rawValue
        case .reviews(let row): row.rawValue
        case .dailyUpdate(let row): row.rawValue
        case .connections(let row): row.rawValue
        case .modules(let row): row.rawValue
        case .updates(let row): row.rawValue
        case .slash: "Slash commands"
        case .keys: "Keyboard shortcuts"
        case .live: "Live details"
        case .skills: "Skills"
        case .explain: ReviewsSection.explainLabel
        }
    }

    // What the row saves and shows its errors as. The first is the row itself. The slash commands
    // have a second, for the field of a new one, and so has Developer mode, for the caps of the
    // loaded modules. Empty for a row that saves nothing.
    package var ids: [SettingsRowID] {
        switch self {
        case .general(let row): [.general(row)]
        case .reviews(let row): [row.row]
        case .dailyUpdate(let row): [SettingsRowID(.dailyUpdate, row.rawValue)]
        case .connections(let row): [row.row]
        case .modules(.developerMode): [.modules(.developerMode), ModulesSection.loadedCapRow]
        case .modules(let row): [.modules(row)]
        case .updates(let row): [SettingsRowID(.updates, row.rawValue)]
        case .slash: [SlashSection.listRow, SlashSection.newRow]
        case .keys: [KeysSection.row]
        case .explain: [ReviewsSection.explainRow]
        case .live, .skills: []
        }
    }

    private static let byID: [SettingsRowID: SettingsRow] = Dictionary(
        all.flatMap { row in row.ids.map { ($0, row) } }, uniquingKeysWith: { first, _ in first })

    // The row that saves under the ID.
    package init?(_ id: SettingsRowID) {
        guard let row = Self.byID[id] else { return nil }
        self = row
    }
}

// Rows of a page that belong together, with the heading over them.
package struct SettingsGroup: Sendable, Equatable {
    package var title: String?
    package var rows: [SettingsRow]

    package init(_ title: String?, _ rows: [SettingsRow]) {
        self.title = title
        self.rows = rows
    }

    package init(_ rows: [SettingsRow]) { self.rows = rows }
}

package enum SettingsTable {
    package static let automaticTitle = "Automatic work"
    package static let huginnTitle = "Huginn"
    // The one place that says what the name is.
    package static let huginnNote =
        "Reviews pull requests, answers comments, and fixes conflicts and failed checks."

    // The rows of Daily update by group, in the order that DailyUpdateSection draws them.
    private static let when: [DailyUpdateRow] = [.days, .draftTime, .deadline]
    private static let content: [DailyUpdateRow] = [
        .repos, .emails, .mergedPrs, .source, .tools, .you, .doneStates,
    ]
    private static let writing: [DailyUpdateRow] = [.examples, .format, .model]

    // The rows of a page, in the order they show.
    package static func groups(_ page: SettingsPage) -> [SettingsGroup] {
        switch page {
        case .general:
            [
                SettingsGroup(general(.startAtLogin, .terminalApp, .projectApp, .introduction)),
                SettingsGroup(
                    "Updates",
                    [UpdatesRow.version, .lastCheck, .checkNow, .releaseNotes, .auto]
                        .map(SettingsRow.updates)),
            ]
        case .appearance:
            [
                SettingsGroup("Layout", general(.layoutMode, .displayMode, .snap)),
                SettingsGroup(
                    "Overview", general(.overviewStyle, .overviewPosition, .overviewSize)),
                SettingsGroup("Text", general(.scale, .font)),
                SettingsGroup("Background", general(.transparency, .animatedBackground)),
            ]
        case .alerts:
            [SettingsGroup(general(.notifications, .redBoxSound, .rowFlash, .escalation))]
        case .keyboard: [SettingsGroup([.keys])]
        case .sessions:
            [
                SettingsGroup([.live, .general(.poll)]),
                SettingsGroup("Usage", general(.accountUsage)),
                SettingsGroup(SettingsRow.slash.name, [.slash]),
                SettingsGroup(SettingsRow.skills.name, [.skills]),
            ]
        case .pullRequests:
            [
                SettingsGroup(reviews(.watch, .button, .pollInterval)),
                SettingsGroup(
                    automaticTitle, reviews(.autoFix, .resolveConflicts, .pushMerges, .fixCI)),
                SettingsGroup("Commits Bifrost makes", reviews(.signedCommits, .aiCoAuthor)),
                SettingsGroup("Review requests", reviews(.teamRequests, .pauseTime, .ignore)),
                SettingsGroup(
                    huginnTitle,
                    reviews(.requestModel, .reviewModel, .maxSessions, .ticketEdits, .folders)
                        + [.explain]),
                SettingsGroup(
                    "Copies on this Mac", reviews(.identity, .savedCopies, .removeClones)),
            ]
        case .dailyUpdate:
            [
                SettingsGroup(daily([.panel])),
                SettingsGroup("When", daily(when)),
                SettingsGroup("How it\u{2019}s written", daily(writing)),
                SettingsGroup("What goes in it", daily(content)),
                SettingsGroup(DailyUpdateRow.areas.rawValue, daily([.areas])),
            ]
        case .connections:
            [SettingsGroup(ConnectionsRow.allCases.map(SettingsRow.connections))]
        case .modules:
            [
                SettingsGroup("Installed", [.modules(.installed), .modules(.jobsInAll)]),
                SettingsGroup(ModulesRow.slack.rawValue, [.modules(.slack)]),
                SettingsGroup("For developers", [.modules(.developerMode)]),
            ]
        }
    }

    private static func daily(_ rows: [DailyUpdateRow]) -> [SettingsRow] {
        rows.map(SettingsRow.dailyUpdate)
    }

    private static func general(_ rows: GeneralRow...) -> [SettingsRow] {
        rows.map(SettingsRow.general)
    }

    private static func reviews(_ rows: ReviewsSettingsRow...) -> [SettingsRow] {
        rows.map(SettingsRow.reviews)
    }

    package static func rows(_ page: SettingsPage) -> [SettingsRow] {
        groups(page).flatMap(\.rows)
    }

    private struct Place {
        var page: SettingsPage
        var group: SettingsGroup
    }

    private static let places: [SettingsRow: Place] = {
        var places: [SettingsRow: Place] = [:]
        for page in SettingsPage.allCases {
            for group in groups(page) {
                for row in group.rows where places[row] == nil {
                    places[row] = Place(page: page, group: group)
                }
            }
        }
        return places
    }()

    // The page of a row. The test proves that each row has one, so General never stands in.
    package static func page(of row: SettingsRow) -> SettingsPage {
        places[row]?.page ?? .general
    }

    package static func group(of row: SettingsRow) -> SettingsGroup? { places[row]?.group }

    // Where the row is, as a search result says it: "Pull requests › Huginn". A group named
    // after its one row would only say the name twice.
    package static func path(of row: SettingsRow) -> String {
        let group = group(of: row)?.title
        return [page(of: row).title, group == row.name ? nil : group].compactMap(\.self)
            .joined(separator: " › ")
    }
}

// MARK: - What a row needs

// Something else that has to be set before a row does anything.
package enum SettingsNeed: Sendable, CaseIterable {
    case watchGitHub, resolveConflicts, ticketSource, panels, folderTabs

    // The row that gives it, which the link opens.
    package var row: SettingsRow {
        switch self {
        case .watchGitHub: .reviews(.watch)
        case .resolveConflicts: .reviews(.resolveConflicts)
        case .ticketSource: .dailyUpdate(.source)
        case .panels: .general(.layoutMode)
        case .folderTabs: .general(.overviewStyle)
        }
    }

    package var text: String {
        switch self {
        case .watchGitHub, .resolveConflicts: "Needs \(row.name)"
        case .ticketSource: "Needs a ticket source"
        case .panels: "Only used in the Panels layout"
        case .folderTabs: "Only used for folder tabs"
        }
    }

    package func isMet(_ settings: Settings, layout: LayoutMode) -> Bool {
        switch self {
        case .watchGitHub: settings.reviewsWatch
        case .resolveConflicts: settings.reviewsResolveConflicts
        case .ticketSource: settings.dailyUpdate?.source.server != nil
        case .panels: layout == .panels
        case .folderTabs: settings.overview.style == .tabs
        }
    }
}

extension SettingsRow {
    // What the row needs, the first thing to set first.
    package var needs: [SettingsNeed] {
        switch self {
        case .reviews(let row):
            switch row {
            case .watch, .identity, .savedCopies, .removeClones: []
            case .pushMerges: [.watchGitHub, .resolveConflicts]
            case .ticketEdits: [.watchGitHub, .ticketSource]
            case .autoFix, .resolveConflicts, .fixCI, .signedCommits, .aiCoAuthor, .teamRequests,
                .maxSessions, .pauseTime, .pollInterval, .requestModel, .reviewModel, .folders,
                .ignore, .button:
                [.watchGitHub]
            }
        case .explain: [.watchGitHub]
        case .dailyUpdate(.tools), .dailyUpdate(.you), .dailyUpdate(.doneStates),
            .connections(.dailyUpdate):
            [.ticketSource]
        case .connections(.ticketPreparation), .connections(.ticketChanges):
            [.watchGitHub, .ticketSource]
        case .general(.snap), .general(.overviewStyle): [.panels]
        case .general(.overviewPosition), .general(.overviewSize): [.panels, .folderTabs]
        case .general, .dailyUpdate, .connections, .modules, .updates, .slash, .keys, .live,
            .skills:
            []
        }
    }

    // The first need that isn't met, or nil when the row works.
    package func unmet(_ settings: Settings, layout: LayoutMode) -> SettingsNeed? {
        needs.first { !$0.isMet(settings, layout: layout) }
    }
}
