// The Setup dialog (docs/behaviour/live.md, "The Setup dialog"): one panel with a row for each
// optional feature (Live details, the Bifrost skills and Account usage), which shows at the first
// start, one time to people who already use Bifrost, and again from the Introduction row of
// Settings > General.
//
// - SetupDialog opens the dialog. At a start it opens one dialog when the rule of the start
//   allows it (LiveRules.shouldShowSetup, after the first reads of the Live details status and of
//   the skills status). It waits while another dialog shows. After any open of the dialog, the
//   dialog does not open again by itself. Each request of the Introduction row opens a new
//   dialog. An installed plugin, on or off, is already a choice, and SetupDialog saves it.
//   After a choice, the dialog still opens one time when it never showed before (SetupSeen). The
//   note that it showed comes first, so a crash or a full disk can't bring it back at each start.
// - SetupDialogModel is one open of the dialog: what each row shows, its control and its last
//   error. The two plugins change through the live model (LiveModel) and account usage through
//   the settings, so Settings shows the same state.
// - Only Done closes the dialog, and it saves the end of the setup. A change that still runs goes
//   on. Esc and a click outside do nothing (DialogHost).
//
// The shell shows each dialog in the dialog layer of the window (DialogHost.setup). With a test
// home, the dialog does not open by itself unless the test asks (opensAtStart).
import BifrostFoundation
import BifrostLive
import BifrostSessions
import Observation
import OSLog

// first: the dialog of the first start. again: the dialog of the Introduction row, and the one for
// people who already use Bifrost.
package enum SetupMode: Sendable {
    case first, again

    package var title: String {
        switch self {
        case .first: "Welcome to Bifrost"
        case .again: "Get started with Bifrost"
        }
    }
}

// A feature that the dialog offers, in the order of the rows, with its texts.
package enum SetupRow: Sendable, CaseIterable {
    case live, skills, usage

    package static let intro =
        "Make the most of Bifrost with these optional features. You can change them at any time "
        + "in Settings."

    // The plugin behind the row, or nil for account usage, which is a setting.
    var part: LiveModel.Part? {
        switch self {
        case .live: .live
        case .skills: .skills
        case .usage: nil
        }
    }

    package var name: String {
        switch self {
        case .live: "Live details"
        case .skills: "Bifrost skills"
        case .usage: "Account usage"
        }
    }

    package var about: String {
        switch self {
        case .live:
            "See when Claude finishes or needs your attention, alongside live model, context usage "
                + "and cost information."
        case .skills:
            "Give Claude additional skills for reviewing pull requests, resolving comments, "
                + "refining plans and handing over sessions."
        case .usage:
            "Track your Claude plan usage across all your devices, even when you have no active "
                + "sessions."
        }
    }

    // What the user should know before they turn the feature on, or nil. It always shows.
    package var secondary: String? {
        self == .usage
            ? "Uses your existing Claude Code credentials from Keychain. macOS may ask for "
                + "permission." : nil
    }

    // The title of the part of the row that opens and closes.
    package var moreTitle: String {
        self == .usage ? "How this works" : "What this changes"
    }

    static let usageDetails = [
        "Bifrost uses your Claude Code access token to request usage information directly from "
            + "Anthropic approximately every five minutes, and when you open the Usage HUD. Your "
            + "credentials are never saved or logged by Bifrost.",
        "Bifrost reads the login with Apple's security tool, so that's the name macOS shows if it "
            + "asks. Allow covers one read, so macOS can ask again at the next. Always Allow stops "
            + "the question, but then any program you run can read this login with the same tool.",
        "Claude Code renews this token, so updates may pause if you haven't used it for a while.",
        "When disabled, Bifrost uses the usage information reported by your sessions through Live "
            + "details.",
    ]
}

// The control at the right of a row.
package enum SetupControl: Sendable, Hashable {
    // Bifrost reads the state of the plugin, or a change of it runs.
    case progress
    case install
    // Try again: Bifrost could not read the state of the plugin.
    case retry
    case toggle(on: Bool)
}

// One open of the Setup dialog.
@MainActor
@Observable
package final class SetupDialogModel {
    private static let logger = Logger(bifrost: "setup")

    package let mode: SetupMode
    // The reason of the last failed change of each row, until the next press in the row.
    package private(set) var errors: [SetupRow: String] = [:]
    // True after a good change of a plugin, which a session that runs gets after a reload.
    package private(set) var needsReload = false
    // The rows with their details open.
    package var opened: Set<SetupRow> = []
    // True after Done closed the dialog. A closed dialog does nothing.
    package private(set) var isClosed = false
    // The save of the end of the setup that Done started, or nil. A test waits for it.
    @ObservationIgnored package private(set) var saving: Task<Void, Never>?
    // The dialog layer sets this when it shows the dialog. The close of the dialog calls it.
    @ObservationIgnored package var onClose: @MainActor (SetupDialogModel) -> Void = { _ in }
    @ObservationIgnored private let live: LiveModel
    @ObservationIgnored private let store: SettingsStore
    // Why account usage gets no updates (SettingsLinks.accountUsageProblem).
    @ObservationIgnored private let usageProblem: @MainActor () -> AccountUsageProblem?

    package init(
        mode: SetupMode, live: LiveModel, store: SettingsStore,
        usageProblem: @escaping @MainActor () -> AccountUsageProblem?
    ) {
        self.mode = mode
        self.live = live
        self.store = store
        self.usageProblem = usageProblem
    }

    // MARK: - What the rows show

    package func control(_ row: SetupRow) -> SetupControl {
        guard let part = row.part else { return .toggle(on: store.settings.accountUsage) }
        if live.state(part).busy { return .progress }
        return switch part == .live ? live.status?.plugin : live.skillsStatus?.plugin {
        case nil: .progress
        case .unknown: .retry
        case .notInstalled: .install
        case .disabled: .toggle(on: false)
        case .enabled: .toggle(on: true)
        }
    }

    // True when the control of the row is off: one plugin change runs at a time, so each plugin
    // waits for the other. Account usage never waits.
    package func isOff(_ row: SetupRow) -> Bool {
        row.part != nil && LiveModel.Part.allCases.contains { live.state($0).busy }
    }

    // The lines of the part that opens and closes: the changes that Install makes, in their
    // order, or how account usage works.
    package func details(_ row: SetupRow) -> [String] {
        switch row {
        case .live: LiveRules.steps(live.status)
        case .skills: SkillsNotice.steps
        case .usage: SetupRow.usageDetails
        }
    }

    // The lines under the row: the problem of its status and its version notes, or why account
    // usage gets no updates, then the reason of its last failed change.
    package func notes(_ row: SetupRow) -> [String] {
        var notes: [String?] = []
        switch row {
        case .live:
            if case .problem(let message) = live.notice { notes.append(message) }
            notes.append(LiveRules.claudeVersionNotice(live.version, failed: false))
            notes.append(LiveRules.liveVersionNote(live.status))
        case .skills:
            if case .problem(let message) = live.skillsNotice { notes.append(message) }
        case .usage: notes.append(usageProblem()?.message)
        }
        if let error = errors[row], !notes.contains(error) { notes.append(error) }
        return notes.compactMap(\.self)
    }

    // MARK: - The presses

    // A press of the control that the row showed. The second click of a double click finds
    // another control and does nothing, so it can't turn off what the first one installed. The
    // task of the caller ends with the change.
    package func press(_ pressed: SetupControl, _ row: SetupRow) async {
        guard !isClosed, !isOff(row), control(row) == pressed else { return }
        errors[row] = nil
        switch (pressed, row.part) {
        case (.toggle(let on), nil): await setAccountUsage(!on)
        case (.toggle(let on), let part?): await change(row, part, on ? .disable : .enable)
        case (.install, let part?): await change(row, part, .install)
        case (.retry, let part?): await live.press(.retry, part, confirm: nil)
        case (.progress, _), (_, nil): break
        }
    }

    // Done saves the end of the setup, whatever is on, and closes the dialog. A failed save does
    // not keep the dialog open, and the dialog then shows again at the next start.
    package func done() {
        guard !isClosed else { return }
        saving = Self.saveDone(store)
        isClosed = true
        onClose(self)
    }

    private func change(_ row: SetupRow, _ part: LiveModel.Part, _ action: LiveAction) async {
        guard let failure = await live.runAction(action, part) else {
            needsReload = true
            return
        }
        // Done can close the dialog during the change, and then only Settings can show why it
        // failed.
        if isClosed { live.showError(part, failure) } else { errors[row] = failure.message }
    }

    private func setAccountUsage(_ on: Bool) async {
        do throws(SettingsError) {
            try await store.edit { $0.accountUsage = on }
        } catch {
            errors[.usage] = error.message
        }
    }

    // Save the end of the setup (Settings.setupDone). A failed save goes to the log.
    static func saveDone(_ store: SettingsStore) -> Task<Void, Never> {
        Task {
            do throws(SettingsError) {
                try await store.edit { $0.setupDone = true }
            } catch {
                Self.logger.error(
                    "Bifrost can't save the end of the setup: \(error.message, privacy: .private)")
            }
        }
    }
}

// Opens the Setup dialog: one time at a start, and at each request of the Introduction row.
@MainActor
package final class SetupDialog {
    // The env key with which a test home asks for the dialog at the start.
    package static let testKey = "BIFROST_TEST_SETUP"

    // True when the dialog can open by itself at the start: always with no test home, and with
    // a test home only when the env has BIFROST_TEST_SETUP=1. So the dialog never covers the
    // window of a test that does not ask for it.
    package static func opensAtStart(testHome: Bool, environment: [String: String]) -> Bool {
        !testHome || environment[testKey] == "1"
    }

    // The values that the rules read, in one turn of the main actor.
    private struct State: Sendable {
        var status: LiveStatus?
        var skillsRead: Bool
        var setupDone: Bool
        var dialogShows: Bool

        @MainActor
        init(_ settings: SettingsModel) {
            status = settings.live.status
            skillsRead = settings.live.skillsStatus != nil
            setupDone = settings.store.settings.setupDone
            dialogShows = settings.links.dialogShows()
        }
    }

    private static let logger = Logger(bifrost: "setup")

    private let settings: SettingsModel
    private let atStart: Bool
    private let seen: SetupSeen
    private let show: @MainActor (SetupDialogModel) -> Bool
    // True after the dialog of the start opened, after any other open of the dialog, or when this
    // start has nothing to show. Then the dialog does not open again by itself. A test waits for
    // it.
    package private(set) var startHandled = false
    // True after this copy of Bifrost noted that the dialog shows (SetupSeen).
    private var noted = false
    // The note that an open of the dialog started, or nil. A test waits for it.
    package private(set) var noting: Task<Void, Never>?
    // True after the save of an installed plugin as the choice started.
    private var choiceSaved = false
    private var follow: Task<Void, Never>?
    // True while the dialog of the start is due but another dialog shows. A test waits for it.
    package private(set) var waitsForDialog = false

    // settings: the model of the Settings panel, with its live model and its state of the
    // dialogs (SettingsLinks.dialogShows), which the shell gives at its init. The dialog links
    // itself to the model for the Introduction row. atStart: the dialog can open by itself at
    // this start (opensAtStart). seen: the note that the dialog has shown. show: show the dialog
    // in the dialog layer; false when another dialog shows.
    package init(
        settings: SettingsModel, atStart: Bool, seen: SetupSeen,
        show: @escaping @MainActor (SetupDialogModel) -> Bool
    ) {
        self.settings = settings
        self.atStart = atStart
        self.seen = seen
        self.show = show
        settings.setup = self
        let changes = Observations { [settings] in State(settings) }
        follow = Task { [weak self] in
            for await state in changes { await self?.check(state) }
        }
    }

    isolated deinit {
        follow?.cancel()
    }

    // The Introduction row of Settings > General: a new dialog shows the introduction again.
    // While another dialog shows, nothing opens.
    func showIntroduction() {
        open(.again)
    }

    // The rules, in order: the save of an installed plugin as the choice, then the open at the
    // start. Before the first choice the dialog opens at each start. After it, the dialog opens
    // only when this copy of Bifrost could note it first, so it can't come back.
    private func check(_ state: State) async {
        if !state.setupDone, !choiceSaved, LiveRules.setupChosen(state.status) {
            choiceSaved = true
            _ = SetupDialogModel.saveDone(settings.store)
        }
        guard atStart, !startHandled, state.skillsRead, state.status != nil else {
            waitsForDialog = false
            return
        }
        guard !state.dialogShows else {
            waitsForDialog = true
            return
        }
        if LiveRules.shouldShowSetup(setupDone: state.setupDone, state.status) {
            open(.first)
        } else {
            if !noted {
                await note()
                if !noted { startHandled = true }
            }
            // The Introduction row can open the dialog during the note.
            if !startHandled { open(.again) }
        }
        waitsForDialog = !startHandled
    }

    // Note that the dialog shows. A note that fails goes to the log.
    private func note() async {
        switch await seen.claim() {
        case .first: noted = true
        case .seen: break
        case .failed(let error):
            Self.logger.error(
                "Bifrost can't note that the setup has shown: \(error.message, privacy: .private)")
        }
    }

    private func open(_ mode: SetupMode) {
        let model = SetupDialogModel(
            mode: mode, live: settings.live, store: settings.store,
            usageProblem: { [settings] in settings.links.accountUsageProblem() })
        guard show(model) else { return }
        startHandled = true
        if !noted { noting = Task { await self.note() } }
    }
}
