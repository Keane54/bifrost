// The labels of the rows of Settings (docs/behaviour/settings.md, "Where each row lives"). Each row
// shows its label, and the search finds it by that and by its other words (SettingsRowText).

// The rows of Settings > General, in the order of the rows in the section. The raw value is the
// label of the row.
package enum GeneralRow: String, Sendable, CaseIterable {
    case terminalApp = "Terminal app"
    case projectApp = #"Default app for "Open project""#
    case escalation = "Escalation time"
    case rowFlash = "Row flash"
    case notifications = "macOS notification"
    case redBoxSound = "Sound for red alerts"
    case startAtLogin = "Start at login"
    case accountUsage = "Account usage from Anthropic"
    case poll = "Poll interval"
    case snap = "Snap distance"
    case transparency = "Panel transparency"
    case animatedBackground = "Animated background"
    case scale = "Interface scale"
    case font = "Terminal font"
    case displayMode = "Display mode"
    case layoutMode = "Layout"
    // Of the Overview.
    case overviewStyle = "Style"
    case overviewPosition = "Position"
    case overviewSize = "Size"
    case introduction = "Introduction"
}

// The rows of Settings > Modules: the Slack group, then the installed modules, with their buttons
// and list under the hint, then the daily cap for all modules, then Developer mode, with Load from
// folder… and the modules loaded from a folder under its own. The raw value is the label of the
// row.
package enum ModulesRow: String, Sendable, CaseIterable {
    case slack = "Slack"
    case installed = "Installed modules"
    // From the plan's texts the user approved on 2026-12-16.
    case jobsInAll = "Daily jobs for all modules"
    case developerMode = "Developer mode"
}

// What a row saves as. The model keeps the save state and the error of each one
// (docs/behaviour/settings.md, "Saving"). The section only tells rows with the same name apart.
package struct SettingsRowID: Hashable, Sendable {
    package var section: SettingsSection
    // The label of the row, or a word of its own for a row that's more than one.
    package var name: String

    package init(_ section: SettingsSection, _ name: String) {
        self.section = section
        self.name = name
    }

    // The row of a row of Settings > General.
    package static func general(_ row: GeneralRow) -> SettingsRowID {
        SettingsRowID(.general, row.rawValue)
    }

    // The row of a row of Settings > Modules.
    package static func modules(_ row: ModulesRow) -> SettingsRowID {
        SettingsRowID(.modules, row.rawValue)
    }
}
