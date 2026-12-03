// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the Developer mode check
// box, and while it's on, Load from folder… and the list of modules loaded from a folder, each
// with its tier, Open, Reload and Remove. A module that asks for permissions gets an arrow that
// opens its row, with a switch for each permission and, when it asks for module jobs, their model,
// daily cap and the day's count. Only a build with the module host has any of this, so a Bifrost
// Dev build made without the host shows how to build it, any other build keeps the later text,
// and the search doesn't look at the section. The module system lives in Heimdall, and the shell
// maps its hub to the links below, so Settings knows nothing of it.
import BifrostFoundation
import BifrostLook
import BifrostSessions
import SwiftUI

// A permission the module asks for, as its open row shows it: Bifrost's title for it, the
// author's reason as the manifest gives it, whether it's granted now, and whether its switch can
// change, which it can't while the permission it needs is off.
package struct ModulePermissionRow: Equatable, Sendable {
    // The permission's id in the manifest, which setPermission gets back.
    package var id: String
    package var title: String
    package var reason: String
    package var on: Bool
    package var enabled: Bool

    package init(id: String, title: String, reason: String, on: Bool, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.reason = reason
        self.on = on
        self.enabled = enabled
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

    package init(
        id: String, name: String, folder: String, problem: String? = nil,
        tier: String = "Standard", permissions: [ModulePermissionRow] = [],
        jobs: ModuleJobsRow? = nil
    ) {
        self.id = id
        self.name = name
        self.folder = folder
        self.problem = problem
        self.tier = tier
        self.permissions = permissions
        self.jobs = jobs
    }

    // A module that asks for nothing has nothing to open, so its row has no arrow.
    package var hasDetails: Bool { !permissions.isEmpty || jobs != nil }
}

// How a Load from folder… ended. A cancelled picker keeps the reason of an earlier refusal, as
// only closing it or a load that works takes it away.
package enum ModuleLoad: Equatable, Sendable {
    case loaded
    case cancelled
    case refused(String)
}

// What the section needs from the module system. The shell gives them (SettingsLinks.modules),
// and none, the default, is a build with no module host.
@MainActor
package struct ModulesLinks {
    // True when the build has the module host.
    package var available: @MainActor () -> Bool
    // True in a Bifrost Dev build that was made without the module host, so the section says how
    // to build it rather than that modules come later.
    package var hostMissing: @MainActor () -> Bool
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

    package init(
        available: @escaping @MainActor () -> Bool = { false },
        hostMissing: @escaping @MainActor () -> Bool = { false },
        rows: @escaping @MainActor () -> [DevModuleRow] = { [] },
        load: @escaping @MainActor () async -> ModuleLoad = { .cancelled },
        open: @escaping @MainActor (String) -> Void = { _ in },
        reload: @escaping @MainActor (String) async -> String? = { _ in nil },
        remove: @escaping @MainActor (String) -> Void = { _ in },
        checkFolders: @escaping @MainActor () async -> Void = {},
        setPermission: @escaping @MainActor (String, String, Bool) -> Void = { _, _, _ in },
        setModel: @escaping @MainActor (String, ModelChoice) -> Void = { _, _ in },
        setDailyCap: @escaping @MainActor (String, Int) -> Void = { _, _ in }
    ) {
        self.available = available
        self.hostMissing = hostMissing
        self.rows = rows
        self.load = load
        self.open = open
        self.reload = reload
        self.remove = remove
        self.checkFolders = checkFolders
        self.setPermission = setPermission
        self.setModel = setModel
        self.setDailyCap = setDailyCap
    }

    package static let none = ModulesLinks()
}

// The state of the section that the settings file doesn't keep. The model holds it, so it stays
// when SwiftUI makes the section's views again. The load error clears when Settings closes or
// Developer mode goes off, and the open rows stay open while Bifrost runs.
@MainActor
@Observable
package final class ModulesSectionState {
    // Why the last Load from folder… was refused, until it's closed or a later load works.
    package var loadError: String?
    // True from the press of Load from folder… until the load ends.
    package var loading = false
    // The ids of the module rows whose arrow is open.
    package var openRows: Set<String> = []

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

    private var links: ModulesLinks { model.links.modules }
    private var state: ModulesSectionState { model.modules }

    package var available: Bool { links.available() }
    package var developerMode: Bool { model.store.settings.developerMode }

    // The rows of the loaded modules, only while Developer mode is on.
    package var moduleRows: [DevModuleRow] { developerMode ? links.rows() : [] }

    package func isOpen(_ id: String) -> Bool { state.openRows.contains(id) }

    // The daily cap a typed text sets: a whole number in ModulesRows.dailyCaps, or nil for
    // anything else, which the field ignores.
    package static func dailyCap(_ text: String) -> Int? {
        guard let cap = NumberRow.wholeNumber(text.trimmed()) else { return nil }
        return ModulesRows.dailyCaps.contains(cap) ? cap : nil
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

    package func remove(_ id: String) {
        links.remove(id)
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

    // MARK: - The view

    package var body: some View {
        if available {
            CheckRow(
                model: model, row: .modules(.developerMode),
                label: ModulesRow.developerMode.rawValue, hint: ModulesRows.developerModeHint,
                isOn: developerMode, set: { $0.developerMode = $1 }
            ) {
                if developerMode { detail(PanelStyle(model)) }
            }
            .task { await links.checkFolders() }
        } else if links.hostMissing() {
            let style = PanelStyle(model)
            Text(ModulesRows.noHostHint)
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

// One loaded module: the arrow, its name, id and tier, the folder it came from, and its buttons on
// the right, which drop under the folder when the panel is too narrow for both. A problem shows
// under the row in the error line's look, with no close button, as it stays until the folder's
// back or the module's removed. An open row shows its permissions and module jobs under that.
private struct ModuleRowView: View {
    let section: ModulesSection
    let row: DevModuleRow
    let open: Bool
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: style.points(12)) {
                    HStack(alignment: .top, spacing: style.points(12)) {
                        arrow
                        ModuleInfo(row: row, style: style).frame(
                            minWidth: style.points(220), idealWidth: style.points(220),
                            maxWidth: .infinity, alignment: .leading)
                    }
                    buttons
                }
                VStack(alignment: .leading, spacing: style.points(8)) {
                    HStack(alignment: .top, spacing: style.points(12)) {
                        arrow
                        ModuleInfo(row: row, style: style)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    buttons
                }
            }
            .padding(.horizontal, style.points(12))
            .padding(.vertical, style.points(6))
            if let problem = row.problem {
                ClippedErrorLine(text: problem, metrics: style.metrics, close: nil)
            }
            if open && row.hasDetails {
                ModuleDetails(section: section, row: row, style: style)
                    .padding(.leading, style.points(24))
                    .padding(.bottom, style.points(6))
            }
        }
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
        .accessibilityElement(children: .contain)
    }

    // The arrow points right while the row is closed and down while it's open. A module that asks
    // for nothing keeps the arrow's room, so the names stay in line.
    @ViewBuilder
    private var arrow: some View {
        let size = style.points(16)
        if row.hasDetails {
            let (section, id) = (section, row.id)
            Button {
                section.toggle(id)
            } label: {
                ButtonIcon(icon: .chevronRight, size: style.points(12))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: size, height: size)
            }
            .buttonStyle(IconButtonStyle(style: style))
            .focusable(false)
            .accessibilityLabel(row.name)
        } else {
            Color.clear.frame(width: size, height: size).accessibilityHidden(true)
        }
    }

    private var buttons: some View {
        let (section, id) = (section, row.id)
        return HStack(spacing: style.points(8)) {
            Button(ModulesRows.openButton) { section.open(id) }
            Button(ModulesRows.reloadButton) { Task { await section.reload(id) } }
            Button(ModulesRows.removeButton) { section.remove(id) }
        }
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

// A module's name, id and tier, with the folder it came from under them. Each one is clipped to
// its line, as the name and id come from the manifest and the folder from the disk, so combining
// marks in any of them can't paint over the next row.
struct ModuleInfo: View {
    let row: DevModuleRow
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: style.points(8)) {
                Text(row.name).lineLimit(1).clipped()
                Text(row.id).foregroundStyle(style.dim).lineLimit(1).clipped()
                if !row.tier.isEmpty { TierBadge(text: row.tier, style: style) }
            }
            Text(row.folder).foregroundStyle(style.dim).lineLimit(1).clipped()
        }
    }
}

// What an open row shows: the Permissions group with a switch for each, then the Module jobs group
// with the day's count on its heading, the model and the daily cap, which only shows for a module
// that asks for module jobs.
private struct ModuleDetails: View {
    let section: ModulesSection
    let row: DevModuleRow
    let style: PanelStyle

    var body: some View {
        let (section, id) = (section, row.id)
        VStack(alignment: .leading, spacing: 0) {
            if !row.permissions.isEmpty {
                GroupHeading(text: ModulesRows.permissionsHeading, style: style)
                ForEach(row.permissions, id: \.id) { permission in
                    PermissionSwitch(permission: permission, style: style) { on in
                        section.setPermission(id, permission.id, on)
                    }
                }
            }
            if let jobs = row.jobs {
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
                    CapField(cap: jobs.cap, style: style) { text in
                        section.setDailyCap(id, text: text)
                    }
                }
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
    let style: PanelStyle
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: style.points(12)) {
            Text(label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, style.points(6))
                .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, style.points(12))
        .frame(minHeight: style.points(28))
    }
}

// A permission's switch, with the author's reason under it in quotes, dim, as that part is the
// module's own words. The box shows what's granted now and a change saves at once, like every
// other check box in Settings, unless the row says it can't change. The reason is clipped to its
// frame, so combining marks can't paint over the next permission.
struct PermissionSwitch: View {
    let permission: ModulePermissionRow
    let style: PanelStyle
    let set: @MainActor (Bool) -> Void

    var body: some View {
        let (on, enabled) = (permission.on, permission.enabled)
        VStack(alignment: .leading, spacing: 0) {
            DetailLine(label: permission.title, style: style) {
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
        }
    }
}

// The daily cap's field. Its text sets the cap when the edit ends, a text that isn't a whole
// number from 1 to 500 changes nothing, and either way the field then shows the saved cap. Esc
// puts the saved cap back too.
private struct CapField: View {
    let cap: Int
    let style: PanelStyle
    let save: @MainActor (String) -> Void
    // The text the user typed, or nil while the field shows the saved cap.
    @State private var draft = DraftText()

    var body: some View {
        let (draft, saved) = (draft, String(cap))
        SettingsTextField(
            text: { draft.text ?? saved }, label: ModulesRows.dailyCapLabel, font: style.nsFont,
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
