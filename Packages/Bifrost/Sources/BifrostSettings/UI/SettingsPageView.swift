// One page of Settings: its groups from the table, with the rows that the sections draw.
// Which row is where is only in SettingsTable, and how a row looks is only in the row views, so
// neither is decided here.
import BifrostLook
import SwiftUI

package struct SettingsPageView: View {
    let model: SettingsModel
    let page: SettingsPage

    package init(model: SettingsModel, page: SettingsPage) {
        self.model = model
        self.page = page
    }

    private var navigator: SettingsNavigator { model.navigator }

    package var body: some View {
        if page == .appearance, let preview = model.links.layoutPreview {
            // Over the rows, so it stays in view while they scroll. They keep half of the room.
            GeometryReader { room in
                VStack(spacing: 0) {
                    LayoutPreviewBox(model: model, room: room.size.height / 2, preview: preview)
                    rows
                }
            }
        } else {
            rows
        }
    }

    private var rows: some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical) { SettingsPageContent(model: model, page: page) }
                .onChange(of: navigator.arrivals, initial: true) { arrive(scroller) }
        }
    }

    // What a link just unfolded is only there after the next update.
    private func arrive(_ scroller: ScrollViewProxy) {
        guard navigator.page == page, let target = navigator.marked, let row = target.row else {
            return
        }
        Task { @MainActor in
            scroller.scrollTo(SettingsTarget(row), anchor: .center)
            if target.item != nil { scroller.scrollTo(target, anchor: .center) }
        }
    }
}

// What scrolls on a page.
struct SettingsPageContent: View {
    let model: SettingsModel
    let page: SettingsPage

    var body: some View {
        let style = PanelStyle(model)
        let groups = groups
        VStack(alignment: .leading, spacing: 0) {
            if model.store.savesOff { SavesOffNote(style: style) }
            if page == .modules, let problem = model.modulesProblem {
                Text(problem).pageNote(style)
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                SettingsGroupView(model: model, group: group, style: style)
            }
        }
        // The line of a band at the very top is the one under the title already.
        .padding(.top, groups.first?.title == nil ? 0 : -1)
        .padding(.bottom, style.points(SettingsLook.pageEnd))
        .font(style.font(.name))
        .foregroundStyle(SettingsLook.label)
        .environment(\.settingsPage, SettingsPageContext(navigator: model.navigator, style: style))
        .task(id: model.opens) {
            if page == .modules { await model.links.modules.checkFolders() }
        }
    }

    private var groups: [SettingsGroup] {
        SettingsTable.groups(page).compactMap { group in
            let rows = group.rows.filter(model.exists)
            return rows.isEmpty ? nil : SettingsGroup(group.title, rows)
        }
    }
}

// The changes work until Bifrost quits, so without this nobody would know that they're lost then.
struct SavesOffNote: View {
    let style: PanelStyle

    var body: some View {
        SignedNote(style: style, text: SettingsText.savesOff, colour: Look.failed)
            .pageSides(style)
            .padding(.vertical, style.points(10))
    }
}

private struct SettingsGroupView: View {
    let model: SettingsModel
    let group: SettingsGroup
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = group.title { SettingsBand(title: title, style: style) }
            if group.title == SettingsTable.automaticTitle {
                Text(AutomaticWork.line(model.store.settings)).pageNote(style)
            }
            if group.title == SettingsTable.huginnTitle {
                Text(SettingsTable.huginnNote).pageNote(style)
            }
            if group.rows == [.keys] {
                KeyTableView(model: model).arrival(.keys)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(group.rows, id: \.self) { row($0) }
                }
                .groupShape(style)
                .frame(maxWidth: style.points(SettingsLook.pageWidth), alignment: .leading)
            }
        }
        .padding(.top, group.title == nil && group.rows != [.keys] ? style.points(4) : 0)
        .padding(.bottom, style.points(SettingsLook.groupEnd))
    }

    // One view draws all of Daily update's rows in this group, at the place of the first.
    @ViewBuilder
    private func row(_ row: SettingsRow) -> some View {
        if case .dailyUpdate = row {
            if row == dailyRows.first {
                SettingsRowView(model: model, row: row, dailyRows: dailyRows)
            }
        } else {
            SettingsRowView(model: model, row: row)
        }
    }

    private var dailyRows: [SettingsRow] {
        group.rows.filter { if case .dailyUpdate = $0 { true } else { false } }
    }
}

// A row as its section draws it, on its page and in the results of a search.
struct SettingsRowView: View {
    let model: SettingsModel
    let row: SettingsRow
    // The rows of Daily update that show together, or just this one.
    var dailyRows: [SettingsRow]?
    @Environment(\.settingsPage) private var page

    // A row that's made of a SettingRow marks itself, and the others are marked here.
    var body: some View {
        switch row {
        case .general(let general): GeneralSection(model: model).rowView(general)
        case .reviews, .explain: ReviewsSection(model: model).rowView(row)
        case .updates(let updates): UpdatesSection(model: model).rowView(updates)
        case .modules(.developerMode): ModulesSection(model: model).rowView(.developerMode)
        case .modules(let module): ModulesSection(model: model).rowView(module).arrival(row)
        case .dailyUpdate:
            DailyUpdateSection(model: model).environment(\.settingsPage, dailyPage)
        case .connections(let connection): ConnectionsSection(model: model).rowView(connection)
        case .slash: SlashSection(model: model).arrival(row)
        case .keys: KeyTableView(model: model).arrival(row)
        case .live: LiveSection(model: model).arrival(row)
        case .skills: SkillsSection(model: model).arrival(row)
        }
    }

    // Daily update always draws itself whole, so the page says which of its rows show.
    private var dailyPage: SettingsPageContext {
        var page =
            page ?? SettingsPageContext(navigator: model.navigator, style: PanelStyle(model))
        page.rows = Set((dailyRows ?? [row]).flatMap(\.ids))
        return page
    }
}
