// What a row's value is when nobody has changed it, and the change that brings that back
// (docs/behaviour/settings.md, "Changed rows and Reset"). A list has no Reset here, as it would
// throw away what somebody typed, and neither has a text, such as the format of the Daily update.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLook
import BifrostSessions

package struct SettingsRowValue {
    // The default as the row shows it, for example "2 minutes".
    package let defaultText: String
    package let isDefault: (Settings) -> Bool
    package let reset: (inout Settings) -> Void
    // Why these settings can't have the default now, or nil.
    package let refusal: (Settings) -> String?

    package var line: String { "Changed. The default is \(defaultText)." }

    fileprivate init<Value: Equatable>(
        _ field: WritableKeyPath<Settings, Value>, _ text: (Value) -> String
    ) {
        let value = Settings()[keyPath: field]
        defaultText = text(value)
        isDefault = { $0[keyPath: field] == value }
        reset = { $0[keyPath: field] = value }
        refusal = { _ in nil }
    }

    // A field of the Daily update block. No block means its defaults, and a reset never makes one.
    fileprivate init<Value: Equatable>(
        daily field: WritableKeyPath<DailySettings, Value>, _ text: (Value) -> String
    ) {
        let value = DailySettings.defaults[keyPath: field]
        defaultText = text(value)
        isDefault = { ($0.dailyUpdate ?? .defaults)[keyPath: field] == value }
        reset = { $0.dailyUpdate?[keyPath: field] = value }
        // The two times and the days depend on each other, so a default can be refused too.
        refusal = { settings in
            guard var daily = settings.dailyUpdate else { return nil }
            daily[keyPath: field] = value
            return DailyUpdateRows.reason(daily)
        }
    }
}

extension SettingsRow {
    // The value of the row, or nil for a row with a list, a typed text or no setting.
    @MainActor package var value: SettingsRowValue? {
        switch self {
        case .general(let row): Self.value(row)
        case .reviews(let row): Self.value(row)
        case .dailyUpdate(let row): Self.value(row)
        case .modules(.developerMode): SettingsRowValue(\.developerMode, Self.onOff)
        case .updates(.auto): SettingsRowValue(\.autoUpdate, Self.onOff)
        case .connections, .modules, .updates, .slash, .keys, .live, .skills, .explain: nil
        }
    }

    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    private static func model(_ choice: ModelChoice) -> String {
        NewSessionRules.modelOptions().first { $0.value == choice }?.label ?? choice.rawValue
    }

    @MainActor private static func value(_ row: GeneralRow) -> SettingsRowValue? {
        switch row {
        case .terminalApp: SettingsRowValue(\.terminalApp) { _ in "Automatic" }
        case .projectApp: SettingsRowValue(\.shownApp) { _ in "Automatic" }
        case .escalation:
            SettingsRowValue(\.escalationMinutes) { "\($0) minutes" }
        case .rowFlash: SettingsRowValue(\.rowFlash, onOff)
        case .notifications: SettingsRowValue(\.notifications, onOff)
        case .redBoxSound: SettingsRowValue(\.redBoxSound, onOff)
        case .startAtLogin: SettingsRowValue(\.startAtLogin, onOff)
        case .accountUsage: SettingsRowValue(\.accountUsage, onOff)
        case .poll: SettingsRowValue(\.pollSeconds, GeneralSection.pollText)
        case .snap: SettingsRowValue(\.snapDistance) { "\($0) pixels" }
        case .transparency:
            SettingsRowValue(\.panelTransparency, GeneralSection.transparencyText)
        case .animatedBackground: SettingsRowValue(\.animatedBackground, onOff)
        case .scale: SettingsRowValue(\.interfaceScale, GeneralSection.scaleText)
        case .font: SettingsRowValue(\.terminalFont) { "\($0.family), \($0.size) pt" }
        case .overviewStyle:
            SettingsRowValue(\.overview.style) { value in
                GeneralSection.text(of: value, in: GeneralSection.styleChoices)
            }
        case .overviewPosition:
            SettingsRowValue(\.overview.position) { value in
                GeneralSection.text(of: value, in: GeneralSection.positionChoices)
            }
        case .overviewSize:
            SettingsRowValue(\.overview.size) { value in
                GeneralSection.text(of: value, in: GeneralSection.sizeChoices)
            }
        // The window and ui-state.json keep these two, not the settings file.
        case .displayMode, .layoutMode, .introduction: nil
        }
    }

    // Each setting that asks before it turns on is off by default, so a Reset never turns one on.
    @MainActor private static func value(_ row: ReviewsSettingsRow) -> SettingsRowValue? {
        switch row {
        case .watch: SettingsRowValue(\.reviewsWatch, onOff)
        case .button: SettingsRowValue(\.reviewsButtonOpensWindow, onOff)
        case .autoFix: SettingsRowValue(\.reviewsAutoFix, onOff)
        case .resolveConflicts: SettingsRowValue(\.reviewsResolveConflicts, onOff)
        case .pushMerges: SettingsRowValue(\.reviewsPushMerges, onOff)
        case .fixCI: SettingsRowValue(\.reviewsFixCI, onOff)
        case .signedCommits: SettingsRowValue(\.reviewsSignedCommits, onOff)
        case .aiCoAuthor: SettingsRowValue(\.reviewsAICoAuthor, onOff)
        case .teamRequests: SettingsRowValue(\.reviewsTeamRequests, onOff)
        case .maxSessions: SettingsRowValue(\.reviewsMaxSessions) { String($0) }
        case .pauseTime:
            SettingsRowValue(\.reviewsPauseMinutes, ReviewsSection.minutesText)
        case .pollInterval: SettingsRowValue(\.reviewsPollMinutes, ReviewsSection.pollText)
        case .requestModel: SettingsRowValue(\.reviewsRequestModel, model)
        case .reviewModel: SettingsRowValue(\.reviewsReviewModel, model)
        case .ticketEdits, .folders, .ignore, .identity, .savedCopies, .removeClones: nil
        }
    }

    private static func value(_ row: DailyUpdateRow) -> SettingsRowValue? {
        switch row {
        case .mergedPrs: SettingsRowValue(daily: \.mergedPrs, onOff)
        case .draftTime: SettingsRowValue(daily: \.draftTime, \.text)
        case .deadline: SettingsRowValue(daily: \.deadline, \.text)
        case .days: SettingsRowValue(daily: \.days) { _ in "Monday to Friday" }
        case .model: SettingsRowValue(daily: \.model, model)
        default: nil
        }
    }
}

extension SettingsRow {
    // True when the row isn't as it came. A list or a text counts too, though it has no Reset. The
    // keys count one line at a time, and what the settings file doesn't keep isn't known here.
    @MainActor
    package func isChanged(_ settings: Settings) -> Bool {
        if let value { return !value.isDefault(settings) }
        let (first, daily) = (Settings(), settings.dailyUpdate ?? .defaults)
        let firstDaily = DailySettings.defaults
        switch self {
        case .slash: return settings.slashCommands != first.slashCommands
        case .reviews(.folders): return settings.reviewsFolders != first.reviewsFolders
        case .reviews(.ignore): return settings.reviewsIgnore != first.reviewsIgnore
        case .reviews(.ticketEdits): return daily.ticketEdits != firstDaily.ticketEdits
        case .dailyUpdate(.source): return daily.source.server != firstDaily.source.server
        case .dailyUpdate(.tools): return daily.source.tools != firstDaily.source.tools
        case .dailyUpdate(.you): return daily.you != firstDaily.you
        case .dailyUpdate(.format): return daily.format.template != firstDaily.format.template
        case .dailyUpdate(.repos): return daily.repos != firstDaily.repos
        case .dailyUpdate(.emails): return daily.emails != firstDaily.emails
        case .dailyUpdate(.doneStates): return daily.doneStates != firstDaily.doneStates
        case .dailyUpdate(.examples):
            return daily.allExamples != firstDaily.allExamples || daily.style != firstDaily.style
        case .dailyUpdate(.areas): return daily.areas != firstDaily.areas
        case .connections(let row):
            return row.job.map { daily.jobConnections[$0] != nil } ?? false
        default: return false
        }
    }
}

extension Settings {
    // The app of Open project as the row shows it: a saved Finder, which only an older version
    // wrote, shows as Automatic, so it isn't a change either.
    fileprivate var shownApp: ProjectAppID? {
        get { shownProjectApp }
        set { projectApp = newValue }
    }
}
