// Settings > Connections (docs/behaviour/daily-update.md, "Connections"): which MCP servers each
// job of Bifrost gets. The choices are in the Daily update block, next to the ticket source that
// every job has without one. The servers are those of the last Find servers, which this page shares
// with the ticket source (DailyUpdateSectionState).
import BifrostDailyUpdate
import BifrostLook
import SwiftUI

package struct ConnectionsSection: View {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    private var daily: DailySettings { model.store.settings.dailyUpdate ?? .defaults }
    private var state: DailyUpdateSectionState { model.dailyUpdate }

    // MARK: - What a row shows

    package func names(of job: ConnectionJob) -> String { ConnectionsRows.names(daily, job) }

    package func note(of job: ConnectionJob) -> ConnectionNote? {
        ConnectionsRows.note(state.inventory, daily, job)
    }

    // The choices of a ticket job: the ticket source (the value ""), then the servers.
    package func choices(for job: ConnectionJob) -> [RowChoice<String>] {
        [RowChoice("", ConnectionsRows.ticketSource(daily))]
            + servers(for: job).map { RowChoice($0.name, $0.label) }
    }

    private func servers(for job: ConnectionJob) -> [ServerChoice] {
        ConnectionsRows.servers(state.inventory, daily, job)
    }

    private func isChosen(_ name: String, for job: ConnectionJob) -> Bool {
        daily.jobConnections[job]?.contains { $0.name == name } == true
    }

    // MARK: - The choice

    package func findServers() async { await DailyUpdateSection(model: model).findServers() }

    // Choose a server for a ticket job, or "" for the ticket source. For the daily update it adds
    // the server to the ticket source, or takes it away again. nil: nothing to save, or refused.
    @discardableResult
    package func choose(_ name: String, for job: ConnectionJob) -> Task<Bool, Never>? {
        let chosen = daily.jobConnections[job] ?? []
        if job == .dailyUpdate {
            if name == daily.source.server { return nil }
            if isChosen(name, for: job) { return save(chosen.filter { $0.name != name }, for: job) }
        } else if name == chosen.first?.name ?? "" {
            return nil
        }
        if name.isEmpty { return save([], for: job) }
        if let reason = ConnectionsRows.refusal(of: name, in: state.inventory) {
            model.refuse(ConnectionsRow(job).row, reason: reason)
            return nil
        }
        let new = JobConnection(name: name, place: state.inventory?.server(named: name)?.place)
        return save(job == .dailyUpdate ? chosen + [new] : [new], for: job)
    }

    // Go on with the server that the row names at the address that it has now. Another one that
    // moved as well gets its own line after that.
    @discardableResult
    package func acceptChange(for job: ConnectionJob) -> Task<Bool, Never>? {
        guard let name = note(of: job)?.moved,
            let place = state.inventory?.server(named: name)?.place
        else { return nil }
        return edit(job) { $0.move(name, to: place) }
    }

    private func save(_ list: [JobConnection], for job: ConnectionJob) -> Task<Bool, Never>? {
        edit(job) { $0.jobConnections[job] = list.isEmpty ? nil : list }
    }

    // One change of the Daily update block. A choice here holds the ticket source to its address
    // too, also when it's from before. The write tools of the ticket edits go when their server
    // isn't the one for the changes any more.
    private func edit(
        _ job: ConnectionJob, _ change: @escaping (inout DailySettings) -> Void
    ) -> Task<Bool, Never>? {
        let place = state.inventory?.server(named: daily.source.server)?.place
        let edit = { (settings: inout DailySettings) in
            settings.changeConnections {
                change(&$0)
                if $0.source.place == nil { $0.source.place = place }
            }
        }
        var next = daily
        edit(&next)
        let row = ConnectionsRow(job).row
        if let reason = DailyUpdateRows.reason(next) {
            model.refuse(row, reason: reason)
            return nil
        }
        let isToolsGone = !daily.ticketEdits.tools.isEmpty && next.ticketEdits.tools.isEmpty
        let saving = model.save(row) { DailyUpdateSection.change(&$0, edit) }
        let state = state
        return Task {
            let ok = await saving.value
            if ok, isToolsGone { state.sourceNote = ConnectionsRows.toolsGone }
            return ok
        }
    }

    // MARK: - The view

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ConnectionsRow.allCases, id: \.self) { rowView($0) }
        }
    }

    @ViewBuilder
    package func rowView(_ row: ConnectionsRow) -> some View {
        let style = PanelStyle(model)
        SettingRow(model: model, row: row.row, label: row.rawValue, hint: row.hint) {
            if let job = row.job {
                control(job, style).disabled(state.reading || model.isSaving)
            } else if row == .servers {
                if let inventory = state.inventory {
                    Text(ConnectionsRows.found(inventory.servers.count))
                        .foregroundStyle(SettingsLook.second)
                }
                Button(DailyUpdateRows.findServersButton) { Task { await findServers() } }
                    .buttonStyle(SettingsLook.button(style))
                    .disabled(state.reading)
            } else {
                Text(ConnectionsRows.none).foregroundStyle(SettingsLook.second)
            }
        } detail: {
            if let job = row.job {
                noteLine(job, style)
            } else if row == .servers {
                if state.reading { line(DailyUpdateRows.readingLine, style) }
                ErrorLine(model: model, message: state.readError) { state.readError = nil }
            }
        }
    }

    @ViewBuilder
    private func control(_ job: ConnectionJob, _ style: PanelStyle) -> some View {
        let label = ConnectionsRow(job).rawValue
        let servers = servers(for: job)
        if job == .dailyUpdate {
            Menu {
                if let source = daily.source.server {
                    Toggle(source, isOn: .constant(true)).disabled(true)
                }
                ForEach(servers, id: \.name) { server in
                    let isOn = isChosen(server.name, for: job)
                    Toggle(
                        server.label,
                        isOn: Binding(get: { isOn }, set: { _ in choose(server.name, for: job) })
                    )
                    .disabled(!server.enabled && !isOn)
                }
            } label: {
                MenuFace(style: style, text: names(of: job))
            }
            .settingsMenuLook(style, label: label, value: names(of: job))
        } else {
            SettingsMenu(
                style: style, label: label, value: daily.jobConnections[job]?.first?.name ?? "",
                choices: choices(for: job),
                isOff: { name in servers.contains { $0.name == name && !$0.enabled } },
                choose: { choose($0, for: job) })
        }
    }

    @ViewBuilder
    private func noteLine(_ job: ConnectionJob, _ style: PanelStyle) -> some View {
        if job == .ticketChanges, let note = state.sourceNote { line(note, style) }
        if let note = note(of: job) {
            SignedNote(style: style, text: note.text) {
                if note.moved != nil {
                    Button(ConnectionsRows.acceptButton) { acceptChange(for: job) }
                        .buttonStyle(SettingsLook.button(style))
                        .disabled(model.isSaving)
                }
            }
            .pageSides(style)
            .padding(.bottom, style.points(10))
        }
    }

    private func line(_ text: String, _ style: PanelStyle) -> some View {
        Text(text).noteText(style, Look.text)
            .pageSides(style)
            .padding(.bottom, style.points(4))
    }
}
