// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the Slack group
// (SlackGroup), then the installed modules (InstalledModulesSection) and the daily cap on every
// module's jobs together, which all show whatever the Developer mode setting is, then the
// Developer mode check box, and while it's on, Load from folder… and the list of modules loaded
// from a folder, each with its tier, Open, Reload and Remove. Each dev row has an arrow that
// opens it, with its Use sample data switch and, for a module that asks for them, a switch for
// each permission and the model, daily cap and day's count of its module jobs. Only a build with
// the module host has any of this, so a Bifrost Dev build made without the host shows how to
// build it, a Release app whose bundled host is missing says so, links that give no reason keep
// the later text, and the search doesn't look at the section. The module system and Slack's
// account live in Heimdall, and the shell maps them to the links below, so Settings knows nothing
// of either.
import BifrostFoundation
import BifrostLook
import BifrostSessions
import SwiftUI

// A permission the module asks for, as its open row shows it: Bifrost's title for it, the
// author's reason as the manifest gives it, whether it's granted now, whether its switch can
// change, which it can't while the permission it needs is off, and what it reaches, with a
// button to change that.
package struct ModulePermissionRow: Equatable, Sendable {
    // The permission's id in the manifest, which setPermission gets back.
    package var id: String
    package var title: String
    package var reason: String
    package var on: Bool
    package var enabled: Bool
    // Bifrost's own line under the reason, such as the channels slack-read reads, or nil.
    package var detail: String?
    // The label of the button under it, whose press calls chooseChannels, as Choose channels… is
    // the only one so far, or nil for no button.
    package var action: String?
    // True for one the module says it works without.
    package var optional: Bool
    // Why what the user took away here isn't saved yet, or nil when it is.
    package var warning: String?

    package init(
        id: String, title: String, reason: String, on: Bool, enabled: Bool = true,
        detail: String? = nil, action: String? = nil, optional: Bool = false,
        warning: String? = nil
    ) {
        self.id = id
        self.title = title
        self.reason = reason
        self.on = on
        self.enabled = enabled
        self.detail = detail
        self.action = action
        self.optional = optional
        self.warning = warning
    }
}

// The module jobs of a module that asks for them: the model they run on, the daily cap, and how
// many have run today.
package struct ModuleJobsRow: Equatable, Sendable {
    package var model: ModelChoice
    package var cap: Int
    package var usedToday: Int

    package init(model: ModelChoice, cap: Int, usedToday: Int) {
        self.model = model
        self.cap = cap
        self.usedToday = usedToday
    }
}

// A module loaded from a folder, as its row shows it.
package struct DevModuleRow: Equatable, Sendable {
    package var id: String
    package var name: String
    // The folder it was loaded from, with the home folder shown as "~".
    package var folder: String
    // Why its folder couldn't be read the last time it was started or reloaded, or nil.
    package var problem: String?
    // The tier badge after the id.
    package var tier: String
    // The permissions it asks for, in the order the approval lists them.
    package var permissions: [ModulePermissionRow]
    // Its module jobs, or nil when it doesn't ask for any.
    package var jobs: ModuleJobsRow?
    // True while its calls are answered from sample-data.json in its folder.
    package var sampleData: Bool
    // True for an entry this version of Bifrost can't use, whose row only has Remove.
    package var held: Bool

    package init(
        id: String, name: String, folder: String, problem: String? = nil,
        tier: String = "Standard", permissions: [ModulePermissionRow] = [],
        jobs: ModuleJobsRow? = nil, sampleData: Bool = false, held: Bool = false
    ) {
        self.id = id
        self.name = name
        self.folder = folder
        self.problem = problem
        self.tier = tier
        self.permissions = permissions
        self.jobs = jobs
        self.sampleData = sampleData
        self.held = held
    }
}

// How a Load from folder…, or an install, ended. A cancelled picker or dialog keeps the reason of
// an earlier refusal, as only closing it or a load or install that works takes it away.
package enum ModuleLoad: Equatable, Sendable {
    case loaded
    case cancelled
    case refused(String)
}

// What the section needs from the module system. The shell gives them (SettingsLinks.modules),
// and none, the default, is a build with no module host that doesn't say why.
@MainActor
package struct ModulesLinks {
    // True when the build has the module host.
    package var available: @MainActor () -> Bool
    // What the section says in place of its rows when the build has no host it can run: how to
    // build it in a Bifrost Dev build made without it, or that a Release app's bundled host is
    // missing. Nil keeps the later text.
    package var hostProblem: @MainActor () -> String?
    // The loaded modules, in the order they were loaded. It reads observed values.
    package var rows: @MainActor () -> [DevModuleRow]
    // Asks for a folder and loads the module in it.
    package var load: @MainActor () async -> ModuleLoad
    // Opens every panel of the module.
    package var open: @MainActor (String) -> Void
    // Reads the module's folder again. A refusal also shows as the row's problem.
    package var reload: @MainActor (String) async -> String?
    // Takes the module off the list and closes its panels.
    package var remove: @MainActor (String) -> Void
    // Looks for each module's folder again, so a folder that moved while Bifrost runs shows on
    // its row. The section runs it each time it shows.
    package var checkFolders: @MainActor () async -> Void
    // Turns a permission off at once, or asks in Heimdall's panel before it turns one on, so the
    // switch only shows On once the user has allowed it there.
    package var setPermission:
        @MainActor (_ module: String, _ permission: String, _ on: Bool) -> Void
    // The model the module's jobs run on.
    package var setModel: @MainActor (String, ModelChoice) -> Void
    // The module's daily cap, always within ModulesRows.dailyCaps.
    package var setDailyCap: @MainActor (String, Int) -> Void
    // The daily cap on every module's jobs together, within ModulesRows.dailyCapsInAll, or nil
    // for the standard.
    package var setDailyCapInAll: @MainActor (Int?) -> Void
    // How many jobs every module together has started today, and that cap. It reads observed
    // values.
    package var jobsInAll: @MainActor () -> (used: Int, cap: Int)
    // True while the last change to that cap can't be saved. It reads observed values.
    package var capInAllUnsaved: @MainActor () -> Bool
    // False when nothing can be saved for as long as Bifrost runs, so it isn't trying again.
    package var canSave: @MainActor () -> Bool
    // The installed modules, in the order they were installed. It reads observed values.
    package var installed: @MainActor () -> [InstalledModuleRow]
    // Asks for a folder and installs the module in it, once the user allows it in Heimdall's
    // panel.
    package var installFromFolder: @MainActor () async -> ModuleLoad
    // Opens the install dialog. It ends cancelled when the dialog closes without a ready release,
    // and otherwise with the install's own outcome once Heimdall's panel has had its answer.
    package var installFromGitHub: @MainActor () async -> ModuleLoad
    // Updates the module to what its source offers, once the user says Update in Heimdall's
    // panel. Update to… and Review… both run it. A refusal also shows on the row, as its update
    // state holds it.
    package var update: @MainActor (String) async -> String?
    // Takes the module back to the version before. Why it didn't, or nil when it went back or was
    // called off.
    package var goBack: @MainActor (String) async -> String?
    // Checks every installed module for an update, and ends once each has its answer.
    package var checkForUpdates: @MainActor () async -> Void
    // Turns a dev module's sample data on or off.
    package var setSampleData: @MainActor (String, Bool) -> Void
    // Opens Heimdall's channel picker for the module, from Choose channels… on its slack-read
    // row.
    package var chooseChannels: @MainActor (String) -> Void
    // Slack's connection, for the group at the top of the section.
    package var slack: SlackLinks

    package init(
        available: @escaping @MainActor () -> Bool = { false },
        hostProblem: @escaping @MainActor () -> String? = { nil },
        rows: @escaping @MainActor () -> [DevModuleRow] = { [] },
        load: @escaping @MainActor () async -> ModuleLoad = { .cancelled },
        open: @escaping @MainActor (String) -> Void = { _ in },
        reload: @escaping @MainActor (String) async -> String? = { _ in nil },
        remove: @escaping @MainActor (String) -> Void = { _ in },
        checkFolders: @escaping @MainActor () async -> Void = {},
        setPermission: @escaping @MainActor (String, String, Bool) -> Void = { _, _, _ in },
        setModel: @escaping @MainActor (String, ModelChoice) -> Void = { _, _ in },
        setDailyCap: @escaping @MainActor (String, Int) -> Void = { _, _ in },
        setDailyCapInAll: @escaping @MainActor (Int?) -> Void = { _ in },
        jobsInAll: @escaping @MainActor () -> (used: Int, cap: Int) = { (used: 0, cap: 0) },
        capInAllUnsaved: @escaping @MainActor () -> Bool = { false },
        canSave: @escaping @MainActor () -> Bool = { true },
        installed: @escaping @MainActor () -> [InstalledModuleRow] = { [] },
        installFromFolder: @escaping @MainActor () async -> ModuleLoad = { .cancelled },
        installFromGitHub: @escaping @MainActor () async -> ModuleLoad = { .cancelled },
        update: @escaping @MainActor (String) async -> String? = { _ in nil },
        goBack: @escaping @MainActor (String) async -> String? = { _ in nil },
        checkForUpdates: @escaping @MainActor () async -> Void = {},
        setSampleData: @escaping @MainActor (String, Bool) -> Void = { _, _ in },
        chooseChannels: @escaping @MainActor (String) -> Void = { _ in },
        slack: SlackLinks = .none
    ) {
        self.available = available
        self.hostProblem = hostProblem
        self.rows = rows
        self.load = load
        self.open = open
        self.reload = reload
        self.remove = remove
        self.checkFolders = checkFolders
        self.setPermission = setPermission
        self.setModel = setModel
        self.setDailyCap = setDailyCap
        self.setDailyCapInAll = setDailyCapInAll
        self.jobsInAll = jobsInAll
        self.capInAllUnsaved = capInAllUnsaved
        self.canSave = canSave
        self.installed = installed
        self.installFromFolder = installFromFolder
        self.installFromGitHub = installFromGitHub
        self.update = update
        self.goBack = goBack
        self.checkForUpdates = checkForUpdates
        self.setSampleData = setSampleData
        self.chooseChannels = chooseChannels
        self.slack = slack
    }

    package static let none = ModulesLinks()
}

// The state of the section that the settings file doesn't keep. The model holds it, so it stays
// when SwiftUI makes the section's views again. The load error clears when Settings closes or
// Developer mode goes off, the install error and the Go back refusals when Settings closes, and
// the open rows and the closed update problems stay while Bifrost runs.
@MainActor
@Observable
package final class ModulesSectionState {
    // Why the last Load from folder… was refused, until it's closed or a later load works.
    package var loadError: String?
    // True from the press of Load from folder… until the load ends.
    package var loading = false
    // The ids of the module rows whose arrow is open.
    package var openRows: Set<String> = []
    // Why the last Install from GitHub… or Install from folder… was refused, until it's closed or
    // a later install works.
    package var installError: String?
    // True from the press of either install button until that install ends.
    package var installing = false
    // True from the press of Check for updates until every check has ended.
    package var checking = false
    // The installed rows with an Update or a Go back under way, whose buttons for those are off
    // meanwhile.
    package var working: Set<String> = []
    // Why the last Go back of each installed row was refused, by id, until it's closed or the row
    // is pressed again.
    package var refusals: [String: String] = [:]
    // The update problem each installed row's close button hid, by id. It stays hidden until the
    // row's update state changes, as the next check does.
    package var closed: [String: UpdateRow] = [:]
    // True while the Slack group's Use your own Slack app is open.
    package var ownAppOpen = false
    // The client ID the user typed, or nil while the field shows the one in use.
    package var ownClientIDDraft: String?
    // Why the last Use this app was refused, until the field changes or an app is in use.
    package var ownAppRefusal: String?
    // True from a press of Use this app or Use Bifrost's app until the change has ended.
    package var changingApp = false

    package init() {}
}

package struct ModulesSection: View {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    package static let rows = ModulesRow.allCases

    // The model choices of module jobs, with the New session dialog's labels.
    package static let modelChoices = NewSessionRules.modelChoices.map {
        RowChoice($0.value, $0.label)
    }

    var links: ModulesLinks { model.links.modules }
    var state: ModulesSectionState { model.modules }

    package var available: Bool { links.available() }
    package var developerMode: Bool { model.store.settings.developerMode }

    // The rows of the loaded modules, only while Developer mode is on.
    package var moduleRows: [DevModuleRow] { developerMode ? links.rows() : [] }

    // The rows of the installed modules, whether Developer mode is on or off, in a build with the
    // module host.
    package var installedRows: [InstalledModuleRow] { available ? links.installed() : [] }

    package func isOpen(_ id: String) -> Bool { state.openRows.contains(id) }

    // The daily cap a typed text sets: a whole number in ModulesRows.dailyCaps, or nil for
    // anything else, which the field ignores.
    package static func dailyCap(_ text: String) -> Int? {
        guard let cap = NumberRow.wholeNumber(text.trimmed()) else { return nil }
        return ModulesRows.dailyCaps.contains(cap) ? cap : nil
    }

    // The same for the cap on every module's jobs together, in ModulesRows.dailyCapsInAll.
    package static func dailyCapInAll(_ text: String) -> Int? {
        guard let cap = NumberRow.wholeNumber(text.trimmed()) else { return nil }
        return ModulesRows.dailyCapsInAll.contains(cap) ? cap : nil
    }

    // How many jobs every module together has started today, and the cap on them.
    package var jobsInAll: (used: Int, cap: Int) { links.jobsInAll() }

    // What's under the cap for all modules while it can't be saved, in the words a module's own
    // row uses. Nothing but the file holds this cap, so a restart may always undo the change.
    package var capInAllWarning: String? {
        links.capInAllUnsaved()
            ? ModulesRows.unsaved(on: true, afterRestart: true, trying: links.canSave()) : nil
    }

    // MARK: - The actions

    // Load from folder…: one load at a time, and only while Developer mode is on. A cancelled
    // picker leaves the reason of an earlier refusal where it is.
    package func load() async {
        guard developerMode, !state.loading else { return }
        state.loading = true
        defer { state.loading = false }
        switch await links.load() {
        case .loaded: state.loadError = nil
        case .cancelled: break
        case .refused(let reason): state.loadError = reason
        }
    }

    package func open(_ id: String) {
        links.open(id)
    }

    // The hub keeps a refused Reload as the row's problem, so the row already shows it.
    package func reload(_ id: String) async {
        _ = await links.reload(id)
    }

    // The row's lines go with the module, so another module installed later with the same id
    // never shows them.
    package func remove(_ id: String) {
        links.remove(id)
        state.refusals[id] = nil
        state.closed[id] = nil
    }

    // Use this app: the user's own Slack app with the client ID in the field, trimmed as every
    // Settings field is. A refusal stays under the field until it changes, and once the app is
    // in use the field shows its ID again. A change that didn't go through, as when the keychain
    // stopped the Disconnect, keeps what the user typed, so they can try again. Bifrost's own
    // client ID is Bifrost's app, so it goes as Use Bifrost's app does. One change at a time, as
    // each can wait on Slack.
    package func useOwnApp() async {
        guard !state.changingApp else { return }
        let text = (state.ownClientIDDraft ?? links.slack.ownClientID() ?? "").trimmed()
        if links.slack.isBifrostsApp(text) { return await useBifrostsApp() }
        state.changingApp = true
        defer { state.changingApp = false }
        let refusal = await links.slack.setOwnClientID(text)
        state.ownAppRefusal = refusal
        if refusal == nil, links.slack.ownClientID() == text { state.ownClientIDDraft = nil }
    }

    // Use Bifrost's app: back to Bifrost's shared app, which empties the field once it's in use.
    package func useBifrostsApp() async {
        guard !state.changingApp else { return }
        state.changingApp = true
        defer { state.changingApp = false }
        _ = await links.slack.setOwnClientID(nil)
        state.ownAppRefusal = nil
        if links.slack.ownClientID() == nil { state.ownClientIDDraft = nil }
    }

    // The arrow opens a module's row, or closes it again.
    package func toggle(_ id: String) {
        if !state.openRows.insert(id).inserted { state.openRows.remove(id) }
    }

    package func setPermission(_ module: String, _ permission: String, _ on: Bool) {
        links.setPermission(module, permission, on)
    }

    package func setModel(_ module: String, _ choice: ModelChoice) {
        links.setModel(module, choice)
    }

    package func setDailyCap(_ module: String, text: String) {
        guard let cap = Self.dailyCap(text) else { return }
        links.setDailyCap(module, cap)
    }

    package func setDailyCapInAll(text: String) {
        guard let cap = Self.dailyCapInAll(text) else { return }
        links.setDailyCapInAll(cap)
    }

    package func setSampleData(_ module: String, _ on: Bool) {
        links.setSampleData(module, on)
    }

    package func chooseChannels(_ module: String) {
        links.chooseChannels(module)
    }

    // MARK: - The view

    package var body: some View {
        if available {
            SlackGroup(section: self, style: PanelStyle(model))
            InstalledModulesSection(section: self, style: PanelStyle(model))
            JobsInAllRow(section: self, style: PanelStyle(model))
            CheckRow(
                model: model, row: .modules(.developerMode),
                label: ModulesRow.developerMode.rawValue, hint: ModulesRows.developerModeHint,
                isOn: developerMode, set: { $0.developerMode = $1 }
            ) {
                if developerMode { detail(PanelStyle(model)) }
            }
            .task { await links.checkFolders() }
        } else if let problem = links.hostProblem() {
            let style = PanelStyle(model)
            Text(problem)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(12))
                .padding(.vertical, style.points(8))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LaterSection(model: model)
        }
    }

    // Load from folder… with the reason of a refused load under it, then the modules or the line
    // that says there are none yet.
    @ViewBuilder
    private func detail(_ style: PanelStyle) -> some View {
        let error = state.loadError
        VStack(alignment: .leading, spacing: 0) {
            Button(ModulesRows.loadButton) { Task { await load() } }
                .buttonStyle(DialogButtonStyle(style: style))
                .disabled(state.loading)
                .padding(.horizontal, style.points(12))
                .padding(.top, style.points(4))
                .padding(.bottom, style.points(error == nil ? 8 : 6))
            if let error {
                ClippedErrorLine(text: error, metrics: style.metrics) { state.loadError = nil }
                    .padding(.horizontal, style.points(8))
                    .padding(.bottom, style.points(8))
            }
        }
        let rows = moduleRows
        if rows.isEmpty {
            Text(ModulesRows.emptyList)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(12))
                .padding(.bottom, style.points(8))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(rows, id: \.id) { row in
                ModuleRowView(section: self, row: row, open: isOpen(row.id), style: style)
            }
        }
    }
}

// One loaded module: the arrow, its name, id and tier, the folder it came from, and Open, Reload
// and Remove. A problem shows under the row in the error line's look, with no close button, as it
// stays until the folder's back or the module's removed. An open row shows the Use sample data
// switch, then its permissions and module jobs. With sample data on, a problem is most likely the
// sample file's, so an open row shows it under the switch, as the mockup has it, and a closed one
// keeps it under its line.
private struct ModuleRowView: View {
    let section: ModulesSection
    let row: DevModuleRow
    let open: Bool
    let style: PanelStyle

    var body: some View {
        let (section, id) = (section, row.id)
        let open = open && !row.held
        let underSwitch = open && row.sampleData
        ModuleRowFrame(
            name: row.name, openable: !row.held, open: open,
            info: ModuleInfo(row: row, style: style),
            style: style, toggle: { section.toggle(id) }
        ) {
            if !row.held {
                Button(ModulesRows.openButton) { section.open(id) }
                Button(ModulesRows.reloadButton) { Task { await section.reload(id) } }
            }
            Button(ModulesRows.removeButton) { section.remove(id) }
        } below: {
            if let problem = row.problem, !underSwitch {
                ClippedErrorLine(text: problem, metrics: style.metrics, close: nil)
            }
            if open {
                ModuleDetails(
                    section: section, id: id, permissions: row.permissions, jobs: row.jobs,
                    style: style
                ) {
                    SampleSwitch(
                        on: row.sampleData, problem: underSwitch ? row.problem : nil, style: style
                    ) { on in
                        section.setSampleData(id, on)
                    }
                }
            }
        }
    }
}

// What every module row shares: the arrow, the module's info and its buttons on the right, which
// drop under the info when the panel is too narrow for both, then what the row shows under that,
// with the edge line along its top. A row with nothing to open keeps the arrow's room, so the
// names stay in line.
struct ModuleRowFrame<Buttons: View, Below: View>: View {
    // The module's name, which the arrow reads out.
    let name: String
    let openable: Bool
    let open: Bool
    let info: ModuleInfo
    let style: PanelStyle
    let toggle: @MainActor () -> Void
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let below: Below

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: style.points(12)) {
                    HStack(alignment: .top, spacing: style.points(12)) {
                        arrow
                        info.frame(
                            minWidth: style.points(220), idealWidth: style.points(220),
                            maxWidth: .infinity, alignment: .leading)
                    }
                    buttonRow
                }
                VStack(alignment: .leading, spacing: style.points(8)) {
                    HStack(alignment: .top, spacing: style.points(12)) {
                        arrow
                        info.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    buttonRow
                }
            }
            .padding(.horizontal, style.points(12))
            .padding(.vertical, style.points(6))
            below
        }
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
        .accessibilityElement(children: .contain)
    }

    // The arrow points right while the row is closed and down while it's open.
    @ViewBuilder
    private var arrow: some View {
        let size = style.points(16)
        if openable {
            Button {
                toggle()
            } label: {
                ButtonIcon(icon: .chevronRight, size: style.points(12))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: size, height: size)
            }
            .buttonStyle(IconButtonStyle(style: style))
            .focusable(false)
            .accessibilityLabel(name)
        } else {
            Color.clear.frame(width: size, height: size).accessibilityHidden(true)
        }
    }

    private var buttonRow: some View {
        HStack(spacing: style.points(8)) { buttons }
            .buttonStyle(DialogButtonStyle(style: style))
            .fixedSize()
    }
}

// A refused load's reason, or a module's problem, in the error line's look. Either can quote the
// manifest, so it's clipped to its line like the module's own text, and combining marks in it
// can't paint over what's under it.
struct ClippedErrorLine: View {
    let text: String
    let metrics: CanvasMetrics
    let close: (@MainActor () -> Void)?

    var body: some View {
        ErrorLineView(text: text, metrics: metrics, close: close).clipped()
    }
}

// A module's name, id and tier, with a line under them: the folder a dev module came from, or an
// installed module's version and source, and for an installed one where it stands with its
// updates. Each one is clipped to its line, as the name and id come from the manifest and the
// folder from the disk, so combining marks in any of them can't paint over the next row.
struct ModuleInfo: View {
    let name: String
    let id: String
    let tier: String
    let detail: String
    // An installed module's update line, and whether it reads as a warning.
    var status: (text: String, warn: Bool)?
    let style: PanelStyle

    init(row: DevModuleRow, style: PanelStyle) {
        name = row.name
        id = row.id
        tier = row.tier
        detail = row.folder
        self.style = style
    }

    init(row: InstalledModuleRow, style: PanelStyle) {
        name = row.name
        id = row.id
        tier = row.tier
        detail =
            row.source.isEmpty
            ? row.version : ModulesRows.detail(version: row.version, source: row.source)
        status = row.status
        self.style = style
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: style.points(8)) {
                Text(name).lineLimit(1).clipped()
                Text(id).foregroundStyle(style.dim).lineLimit(1).clipped()
                if !tier.isEmpty { TierBadge(text: tier, style: style) }
            }
            if !detail.isEmpty {
                Text(detail).foregroundStyle(style.dim).lineLimit(1).clipped()
            }
            if let status {
                Text(status.text)
                    .foregroundStyle(status.warn ? ThemeTokens.boxYellow.color : style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
            }
        }
    }
}

// What an open row shows: whatever the row puts first, which is a dev module's Use sample data
// switch, then the Permissions group with a switch for each, with what it reaches and Choose
// channels… where it has them, then the Module jobs group with the day's count on its heading,
// the model and the daily cap, which only shows for a module that asks for module jobs.
struct ModuleDetails<Top: View>: View {
    let section: ModulesSection
    let id: String
    let permissions: [ModulePermissionRow]
    let jobs: ModuleJobsRow?
    let style: PanelStyle
    @ViewBuilder let top: Top

    var body: some View {
        let (section, id) = (section, id)
        VStack(alignment: .leading, spacing: 0) {
            top
            if !permissions.isEmpty {
                GroupHeading(text: ModulesRows.permissionsHeading, style: style)
                ForEach(permissions, id: \.id) { permission in
                    PermissionSwitch(
                        permission: permission, style: style,
                        set: { on in section.setPermission(id, permission.id, on) },
                        act: { section.chooseChannels(id) })
                }
            }
            if let jobs {
                GroupHeading(
                    text: ModulesRows.jobsHeading,
                    count: ModulesRows.jobsToday(used: jobs.usedToday, cap: jobs.cap), style: style)
                DetailLine(label: ModulesRows.modelLabel, style: style) {
                    Picker(
                        ModulesRows.modelLabel,
                        selection: Binding(
                            get: { jobs.model }, set: { choice in section.setModel(id, choice) })
                    ) {
                        ForEach(ModulesSection.modelChoices, id: \.self) { choice in
                            Text(choice.text).tag(choice.value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
                DetailLine(label: ModulesRows.dailyCapLabel, style: style) {
                    CapField(cap: jobs.cap, label: ModulesRows.dailyCapLabel, style: style) {
                        section.setDailyCap(id, text: $0)
                    }
                }
            }
        }
        .padding(.leading, style.points(24))
        .padding(.bottom, style.points(6))
    }
}

extension ModuleDetails where Top == EmptyView {
    init(
        section: ModulesSection, id: String, permissions: [ModulePermissionRow],
        jobs: ModuleJobsRow?, style: PanelStyle
    ) {
        self.init(
            section: section, id: id, permissions: permissions, jobs: jobs, style: style,
            top: { EmptyView() })
    }
}

// A dev module's Use sample data switch, with its hint under it and the row's problem under that
// while sample data is on. Like a permission's switch, the box shows what the hub says, and a
// change asks the hub at once.
private struct SampleSwitch: View {
    let on: Bool
    let problem: String?
    let style: PanelStyle
    let set: @MainActor (Bool) -> Void

    var body: some View {
        let on = on
        VStack(alignment: .leading, spacing: 0) {
            DetailLine(label: ModulesRows.sampleDataLabel, style: style) {
                Toggle(isOn: Binding(get: { on }, set: { value in set(value) })) {
                    Text(on ? "On" : "Off")
                }
                .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
                .fixedSize()
                .accessibilityLabel(ModulesRows.sampleDataLabel)
            }
            Text(ModulesRows.sampleDataHint)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(12))
                .padding(.bottom, style.points(4))
            if let problem {
                ClippedErrorLine(text: problem, metrics: style.metrics, close: nil)
            }
        }
    }
}

// The heading of a group in an open row, in the strong text colour, with an optional count at
// its right.
private struct GroupHeading: View {
    let text: String
    var count: String?
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(12)) {
            Text(text).foregroundStyle(ThemeTokens.textStrong.color)
            Spacer(minLength: 0)
            if let count { Text(count).foregroundStyle(style.dim) }
        }
        .padding(.horizontal, style.points(12))
        .padding(.top, style.points(8))
        .padding(.bottom, style.points(2))
    }
}

// A line of an open row: the label at the left, taking the free width and wrapping, and the
// control at the right.
private struct DetailLine<Control: View>: View {
    let label: String
    var badge: String? = nil
    let style: PanelStyle
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: style.points(12)) {
            Text(label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, style.points(6))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let badge { TierBadge(text: badge, style: style) }
            control
        }
        .padding(.horizontal, style.points(12))
        .frame(minHeight: style.points(28))
    }
}

// A permission's switch, with the author's reason under it in quotes, dim, as that part is the
// module's own words, then a warning while what was taken away isn't saved, the row's detail
// and its button. The box shows what's granted now and
// a change saves at once, like every other check box in Settings, unless the row says it can't
// change. The reason and the detail are clipped to their frames, so combining marks can't paint
// over the next permission.
struct PermissionSwitch: View {
    let permission: ModulePermissionRow
    let style: PanelStyle
    let set: @MainActor (Bool) -> Void
    var act: @MainActor () -> Void = {}

    var body: some View {
        let (on, enabled) = (permission.on, permission.enabled)
        VStack(alignment: .leading, spacing: 0) {
            DetailLine(
                label: permission.title, badge: permission.optional ? ModulesRows.optional : nil,
                style: style
            ) {
                Toggle(
                    isOn: Binding(get: { on }, set: { value in if enabled { set(value) } })
                ) {
                    Text(on ? "On" : "Off")
                }
                .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
                .fixedSize()
                .disabled(!enabled)
                .accessibilityLabel(permission.title)
            }
            Text(verbatim: "\"\(permission.reason)\"")
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
                .padding(.horizontal, style.points(12))
                .padding(.bottom, style.points(4))
            if let warning = permission.warning {
                Text(verbatim: warning)
                    .foregroundStyle(ThemeTokens.boxYellow.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(4))
            }
            if let detail = permission.detail {
                Text(verbatim: detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(4))
            }
            if let action = permission.action {
                Button(action) { act() }
                    .buttonStyle(DialogButtonStyle(style: style))
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(6))
            }
        }
    }
}

// A daily cap's field. Its text sets the cap when the edit ends, a text that isn't a whole number
// the cap takes, 1 to 500 for a module's and 1 to 1000 for all modules', changes nothing, and
// either way the field then shows the saved cap. Esc puts the saved cap back too.
private struct CapField: View {
    let cap: Int
    let label: String
    let style: PanelStyle
    let save: @MainActor (String) -> Void
    // The text the user typed, or nil while the field shows the saved cap.
    @State private var draft = DraftText()

    var body: some View {
        let (draft, saved) = (draft, String(cap))
        SettingsTextField(
            text: { draft.text ?? saved }, label: label, font: style.nsFont,
            onChange: { draft.text = $0 }, onEnd: commit,
            onEscape: { composing in
                if composing { return false }
                draft.text = nil
                return true
            }
        )
        .fieldLook(style, width: 64)
    }

    private func commit(_ text: String) {
        if DraftRule.toSave(text, saved: String(cap)) != nil { save(text) }
        draft.text = nil
    }
}

// The daily cap on every module's jobs together, in the look of a Settings row: its label in the
// strong text colour with the cap's field at the right, and how many jobs every module has
// started today under it. The search finds it by its label.
private struct JobsInAllRow: View {
    let section: ModulesSection
    let style: PanelStyle

    var body: some View {
        if section.model.isShown(.modules(.jobsInAll)) {
            let (section, inAll) = (section, section.jobsInAll)
            let label = ModulesRow.jobsInAll.rawValue
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: style.points(12)) {
                    Text(label)
                        .foregroundStyle(ThemeTokens.textStrong.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CapField(cap: inAll.cap, label: label, style: style) { text in
                        section.setDailyCapInAll(text: text)
                    }
                }
                .padding(.horizontal, style.points(12))
                .frame(minHeight: style.points(28))
                Text(ModulesRows.jobsInAll(used: inAll.used, cap: inAll.cap))
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(section.capInAllWarning == nil ? 8 : 4))
                if let warning = section.capInAllWarning {
                    Text(verbatim: warning)
                        .foregroundStyle(ThemeTokens.boxYellow.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, style.points(12))
                        .padding(.bottom, style.points(8))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(style.edge).frame(height: style.points(1))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .preference(key: SettingRowLabels.self, value: [label])
        }
    }
}

// The tier as a small badge, the way the title bar shows its badges.
private struct TierBadge: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        Text(text)
            .font(style.font(10))
            .foregroundStyle(ThemeTokens.text.color)
            .padding(.horizontal, style.points(5))
            .padding(.vertical, style.points(1))
            .background(
                ThemeTokens.hover.color, in: RoundedRectangle(cornerRadius: style.points(3)))
            .fixedSize()
    }
}
