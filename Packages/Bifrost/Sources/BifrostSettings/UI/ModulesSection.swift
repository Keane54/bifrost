// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the Developer mode check
// box, and while it's on, Load from folder… and the list of modules loaded from a folder, each
// with Open, Reload and Remove. Only a build with the module host has any of this, so any other
// build keeps the later text and the search doesn't look at the section. The module system lives
// in Heimdall, and the shell maps its hub to the links below, so Settings knows nothing of it.
import BifrostLook
import SwiftUI

// A module loaded from a folder, as its row shows it.
package struct DevModuleRow: Equatable, Sendable {
    package var id: String
    package var name: String
    // The folder it was loaded from, with the home folder shown as "~".
    package var folder: String
    // Why its folder couldn't be read the last time it was started or reloaded, or nil.
    package var problem: String?

    package init(id: String, name: String, folder: String, problem: String? = nil) {
        self.id = id
        self.name = name
        self.folder = folder
        self.problem = problem
    }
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

    package init(
        available: @escaping @MainActor () -> Bool = { false },
        rows: @escaping @MainActor () -> [DevModuleRow] = { [] },
        load: @escaping @MainActor () async -> ModuleLoad = { .cancelled },
        open: @escaping @MainActor (String) -> Void = { _ in },
        reload: @escaping @MainActor (String) async -> String? = { _ in nil },
        remove: @escaping @MainActor (String) -> Void = { _ in },
        checkFolders: @escaping @MainActor () async -> Void = {}
    ) {
        self.available = available
        self.rows = rows
        self.load = load
        self.open = open
        self.reload = reload
        self.remove = remove
        self.checkFolders = checkFolders
    }

    package static let none = ModulesLinks()
}

// The state of the section that the settings file doesn't keep. The model holds it, so it stays
// when SwiftUI makes the section's views again, and it clears when Settings closes or Developer
// mode goes off.
@MainActor
@Observable
package final class ModulesSectionState {
    // Why the last Load from folder… was refused, until it's closed or a later load works.
    package var loadError: String?
    // True from the press of Load from folder… until the load ends.
    package var loading = false

    package init() {}
}

package struct ModulesSection: View {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    package static let rows = ModulesRow.allCases

    private var links: ModulesLinks { model.links.modules }
    private var state: ModulesSectionState { model.modules }

    package var available: Bool { links.available() }
    package var developerMode: Bool { model.store.settings.developerMode }

    // The rows of the loaded modules, only while Developer mode is on.
    package var moduleRows: [DevModuleRow] { developerMode ? links.rows() : [] }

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
                ErrorLineView(text: error, metrics: style.metrics) { state.loadError = nil }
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
                ModuleRowView(
                    row: row, style: style, open: { open(row.id) },
                    reload: { Task { await reload(row.id) } }, remove: { remove(row.id) })
            }
        }
    }
}

// One loaded module: its name and id, the folder it came from, and its buttons on the right,
// which drop under the folder when the panel is too narrow for both. A problem shows under the
// row in the error line's look, with no close button, as it stays until the folder's back or the
// module's removed.
private struct ModuleRowView: View {
    let row: DevModuleRow
    let style: PanelStyle
    let open: @MainActor () -> Void
    let reload: @MainActor () -> Void
    let remove: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: style.points(12)) {
                    info.frame(
                        minWidth: style.points(220), idealWidth: style.points(220),
                        maxWidth: .infinity, alignment: .leading)
                    buttons
                }
                VStack(alignment: .leading, spacing: style.points(8)) {
                    info.frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
            }
            .padding(.horizontal, style.points(12))
            .padding(.vertical, style.points(6))
            if let problem = row.problem {
                ErrorLineView(text: problem, metrics: style.metrics, close: nil)
            }
        }
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
        .accessibilityElement(children: .contain)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: style.points(8)) {
                Text(row.name).lineLimit(1)
                Text(row.id).foregroundStyle(style.dim).lineLimit(1)
            }
            Text(row.folder).foregroundStyle(style.dim).lineLimit(1)
        }
    }

    private var buttons: some View {
        HStack(spacing: style.points(8)) {
            Button(ModulesRows.openButton, action: open)
            Button(ModulesRows.reloadButton, action: reload)
            Button(ModulesRows.removeButton, action: remove)
        }
        .buttonStyle(DialogButtonStyle(style: style))
        .fixedSize()
    }
}
