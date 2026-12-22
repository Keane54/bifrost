// The installed modules in Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"),
// which show above Developer mode in any build with the module host, whether Developer mode is on
// or off: Install from GitHub…, Install from folder… and Check for updates with the reason of a
// refused install under them, then a row for each installed module with its version and source,
// where it stands with its updates, and Open, Update to…, Review…, Go back to… and Remove. A
// module that asks for permissions gets an arrow that opens its row, like a dev module's, but no
// sample data switch. Settings knows nothing of Heimdall: the shell maps its installed modules to
// these rows, with the texts filled in.
import BifrostFoundation
import BifrostLook
import SwiftUI

// Where an installed module stands with its updates, as its row shows it. available carries the
// version on offer, which its Update to… button names, and needsAllow and problem carry the
// finished line.
package enum UpdateRow: Equatable, Sendable {
    case checking, upToDate
    case available(String)
    // The user said Not now to a version that asks for more, so Review… replaces Update to….
    case needsAllow(String)
    // Why the source's offer can't be used, or why a check or an update didn't go ahead with
    // nothing left on offer.
    case problem(String)
    // A check or an update of the version on offer didn't go ahead for a passing reason, such as
    // GitHub being out of reach, so the row says why and keeps Update to… to try again, or
    // Review… with the needsAllow line when that version asks for more.
    case retry(version: String, needsAllow: String?, problem: String)

    // Why the update can't go ahead, which shows under the row with a close button, or nil.
    var problemText: String? {
        switch self {
        case .problem(let text), .retry(_, _, let text): text
        case .checking, .upToDate, .available, .needsAllow: nil
        }
    }
}

// An installed module, as its row shows it.
package struct InstalledModuleRow: Equatable, Sendable {
    package var id: String
    package var name: String
    package var version: String
    // Where it came from: a repo's owner/name, or a folder with the home shown as "~".
    package var source: String
    // The tier badge after the id.
    package var tier: String
    // Why the module can't run, such as files that changed on disk, or nil.
    package var problem: String?
    // Where it stands with its updates, or nil before the first check.
    package var update: UpdateRow?
    // The version Go back returns to, only while it's older than the installed one, or nil.
    package var goBack: String?
    // The permissions it asks for, in the order the approval lists them.
    package var permissions: [ModulePermissionRow]
    // Its module jobs, or nil when it doesn't ask for any.
    package var jobs: ModuleJobsRow?
    // True for an entry this version of Bifrost can't use, whose row only has Remove. It has no
    // tier or source, and a version only when the entry gives one.
    package var held: Bool

    package init(
        id: String, name: String, version: String, source: String, tier: String = "Standard",
        problem: String? = nil, update: UpdateRow? = nil, goBack: String? = nil,
        permissions: [ModulePermissionRow] = [], jobs: ModuleJobsRow? = nil, held: Bool = false
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.source = source
        self.tier = tier
        self.problem = problem
        self.update = update
        self.goBack = goBack
        self.permissions = permissions
        self.jobs = jobs
        self.held = held
    }

    // A module that asks for nothing has nothing to open, so its row has no arrow.
    package var hasDetails: Bool { !permissions.isEmpty || jobs != nil }

    // The line under the version while a check runs, once one finds nothing newer, and while a
    // version that asks for more waits for the user, which reads as a warning.
    var status: (text: String, warn: Bool)? {
        switch update {
        case .checking?: (text: ModulesRows.checking, warn: false)
        case .upToDate?: (text: ModulesRows.upToDate, warn: false)
        case .needsAllow(let text)?, .retry(_, let text?, _)?: (text: text, warn: true)
        case .available?, .problem?, .retry?, nil: nil
        }
    }
}

// MARK: - The actions

extension ModulesSection {
    // Install from folder…: the system's folder picker, then Heimdall's panel asks. One install
    // runs at a time.
    package func installFromFolder() async {
        await install(links.installFromFolder)
    }

    // Install from GitHub…: the install dialog, then Heimdall's panel asks.
    package func installFromGitHub() async {
        await install(links.installFromGitHub)
    }

    // A refused install shows its reason under the buttons until it's closed, Settings closes or a
    // later install works. A cancelled picker or dialog leaves an earlier reason where it is.
    private func install(_ run: @MainActor () async -> ModuleLoad) async {
        guard available, !state.installing else { return }
        state.installing = true
        defer { state.installing = false }
        switch await run() {
        case .loaded: state.installError = nil
        case .cancelled: break
        case .refused(let reason): state.installError = reason
        }
    }

    // Check for updates is off from its press until every check has ended, and meanwhile each
    // row says it's checking.
    package func checkForUpdates() async {
        guard available, !state.checking else { return }
        state.checking = true
        defer { state.checking = false }
        await links.checkForUpdates()
    }

    // Update to… and Review… both run the update, so Heimdall's panel shows the new version and
    // asks, marking any permission it asks for that the user hasn't allowed. Why an update didn't
    // go ahead comes back as the row's update state, as it does for an Update pressed in the
    // title bar, so the row shows it either way.
    package func update(_ id: String) async {
        guard state.working.insert(id).inserted else { return }
        defer { state.working.remove(id) }
        state.refusals[id] = nil
        state.closed[id] = nil
        _ = await links.update(id)
    }

    // Go back to…: why it was refused shows on the row until it's closed or the row's next press.
    package func goBack(_ id: String) async {
        guard state.working.insert(id).inserted else { return }
        defer { state.working.remove(id) }
        state.refusals[id] = nil
        let refusal = await links.goBack(id)
        state.refusals[id] = refusal
    }

    // True while the row's Update or Go back runs, which keeps both off.
    package func isWorking(_ id: String) -> Bool { state.working.contains(id) }

    // The line under an installed row, with its close button: why its last Go back was refused,
    // or else why its update can't go ahead, which its update state holds until the next check.
    // A closed update problem stays hidden until the state changes.
    package func refusal(of row: InstalledModuleRow) -> String? {
        if let text = state.refusals[row.id] { return text }
        guard let text = row.update?.problemText, state.closed[row.id] != row.update else {
            return nil
        }
        return text
    }

    // The close button of that line hides only what it shows: a Go back refusal, or else the
    // update problem, which would otherwise go without ever showing.
    package func closeRefusal(of row: InstalledModuleRow) {
        if state.refusals[row.id] != nil {
            state.refusals[row.id] = nil
        } else if row.update?.problemText != nil {
            state.closed[row.id] = row.update
        }
    }

    // The row's update state changed, so a problem its close button hid shows again if it comes
    // back after a later check.
    func updateChanged(_ id: String, to update: UpdateRow?) {
        if let hidden = state.closed[id], hidden != update { state.closed[id] = nil }
    }

    // Forgets the hidden problems of rows whose state moved on while the section wasn't showing.
    func forgetStaleClosed() {
        let rows = installedRows
        let kept = state.closed.filter { id, hidden in
            rows.first { $0.id == id }?.update == hidden
        }
        if kept != state.closed { state.closed = kept }
    }
}

// MARK: - The view

// The Installed modules row: its label in the strong text colour with the hint under it, the
// three buttons with the reason of a refused install under them, then the installed modules or
// the line that says there are none yet. The search finds it by its label.
struct InstalledModulesSection: View {
    let section: ModulesSection
    let style: PanelStyle

    var body: some View {
        let model = section.model
        let label = ModulesRow.installed.rawValue
        if model.isShown(.modules(.installed)) {
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, style.points(12))
                    .frame(minHeight: style.points(28))
                Text(ModulesRows.installedHint)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, style.points(12))
                    .padding(.bottom, style.points(4))
                actions
                list
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(style.edge).frame(height: style.points(1))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .preference(key: SettingRowLabels.self, value: [label])
            .task { section.forgetStaleClosed() }
        }
    }

    // The buttons wrap under each other when the panel is too narrow for them in a line.
    private var actions: some View {
        let (section, state) = (section, section.state)
        let error = state.installError
        let buttons = Group {
            Button(ModulesRows.installFromGitHubButton) {
                Task { await section.installFromGitHub() }
            }
            .disabled(state.installing)
            Button(ModulesRows.installFromFolderButton) {
                Task { await section.installFromFolder() }
            }
            .disabled(state.installing)
            Button(ModulesRows.checkForUpdatesButton) {
                Task { await section.checkForUpdates() }
            }
            .disabled(state.checking)
        }
        .buttonStyle(DialogButtonStyle(style: style))
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: style.points(8)) { buttons }.fixedSize()
                VStack(alignment: .leading, spacing: style.points(8)) { buttons }.fixedSize()
            }
            .padding(.horizontal, style.points(12))
            .padding(.top, style.points(4))
            .padding(.bottom, style.points(error == nil ? 8 : 6))
            if let error {
                ClippedErrorLine(text: error, metrics: style.metrics) { state.installError = nil }
                    .padding(.horizontal, style.points(8))
                    .padding(.bottom, style.points(8))
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        let rows = section.installedRows
        if rows.isEmpty {
            Text(ModulesRows.installedEmpty)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(12))
                .padding(.bottom, style.points(8))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(rows, id: \.id) { row in
                InstalledRowView(
                    section: section, row: row, open: section.isOpen(row.id), style: style)
            }
        }
    }
}

// One installed module: the arrow when it asks for something, its name, id and tier, its version
// and source with where it stands with its updates, and its buttons. Update to… shows while a
// newer version is on offer, Review… in its place once a version that asks for more waits, and Go
// back to… while the version before is older. The module's own problem shows under the row with
// no close button, as it stays until it's fixed, and why an update or Go back didn't go ahead
// shows under that with one, while Update to… or Review… stays when the offer does.
private struct InstalledRowView: View {
    let section: ModulesSection
    let row: InstalledModuleRow
    let open: Bool
    let style: PanelStyle

    var body: some View {
        let (section, row, id) = (section, row, row.id)
        let working = section.isWorking(id)
        ModuleRowFrame(
            name: row.name, openable: row.hasDetails, open: open,
            info: ModuleInfo(row: row, style: style), style: style,
            toggle: { section.toggle(id) }
        ) {
            if !row.held { Button(ModulesRows.openButton) { section.open(id) } }
            switch row.update {
            case .available(let version)?, .retry(let version, .none, _)?:
                Button(ModulesRows.updateButton(version)) { Task { await section.update(id) } }
                    .disabled(working)
            case .needsAllow?, .retry?:
                Button(ModulesRows.reviewButton) { Task { await section.update(id) } }
                    .disabled(working)
            default:
                EmptyView()
            }
            if let version = row.goBack {
                Button(ModulesRows.goBackButton(version)) { Task { await section.goBack(id) } }
                    .disabled(working)
            }
            Button(ModulesRows.removeButton) { section.remove(id) }
        } below: {
            if let problem = row.problem {
                ClippedErrorLine(text: problem, metrics: style.metrics, close: nil)
            }
            if let refusal = section.refusal(of: row) {
                ClippedErrorLine(text: refusal, metrics: style.metrics) {
                    section.closeRefusal(of: row)
                }
            }
            if open && row.hasDetails {
                ModuleDetails(
                    section: section, id: id, permissions: row.permissions, jobs: row.jobs,
                    style: style)
            }
        }
        .onChange(of: row.update) { _, update in section.updateChanged(id, to: update) }
    }
}
