// The results of a search in Settings, and the list of what isn't on its default. They're
// the rows themselves, under the place each one lives, so a switch can be flipped right there. A
// row that's long, such as the work areas, only says what it is and has a button to it. A click
// beside the controls, or Return, goes to the row in its section, and Back comes back here.
import BifrostLook
import SwiftUI

struct SettingsResultsView: View {
    let model: SettingsModel

    private struct Place: Identifiable {
        var id: Int
        var title: String
        var entries: [SettingsEntry]
    }

    // The finder keeps the results of one place together.
    private func places(_ results: [SettingsEntry]) -> [Place] {
        var places: [Place] = []
        for entry in results {
            if places.last?.title == entry.place {
                places[places.count - 1].entries.append(entry)
            } else {
                places.append(Place(id: places.count, title: entry.place, entries: [entry]))
            }
        }
        return places
    }

    private var listsChanges: Bool {
        model.navigator.listsChanges && !model.navigator.isSearching
    }

    var body: some View {
        let style = PanelStyle(model)
        let results = model.navigator.results ?? []
        let chosen = model.navigator.chosen(in: results)
        Group {
            if results.isEmpty {
                Text(
                    listsChanges
                        ? SettingsFinder.noChangesText
                        : SettingsFinder.noMatchText(model.navigator.query)
                )
                    .noteText(style)
                    .pageSides(style)
                    .padding(.vertical, style.points(18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { scroller in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(places(results)) { place in
                                // It doesn't stay at the top here, as it would cover a result
                                // that the arrows just moved to.
                                if !place.title.isEmpty {
                                    SettingsBand(title: place.title, style: style, isPinned: false)
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(place.entries, id: \.lead) { entry in
                                        result(entry, isChosen: entry == chosen, style)
                                            .id(entry.lead)
                                    }
                                }
                                .groupShape(style)
                                .frame(
                                    maxWidth: style.points(SettingsLook.pageWidth),
                                    alignment: .leading
                                )
                                .padding(.bottom, style.points(SettingsLook.groupEnd))
                            }
                        }
                        .padding(.bottom, style.points(SettingsLook.pageEnd))
                    }
                    .onChange(of: chosen?.lead) { _, lead in
                        if let lead { scroller.scrollTo(lead) }
                    }
                }
            }
        }
        .font(style.font(.name))
        .foregroundStyle(SettingsLook.label)
        .environment(
            \.settingsPage,
            SettingsPageContext(navigator: model.navigator, style: style, isResult: true))
    }

    private func result(
        _ entry: SettingsEntry, isChosen: Bool, _ style: PanelStyle
    ) -> some View {
        content(entry, style)
            .chosen(isChosen, style)
            .contentShape(Rectangle())
            .onTapGesture { model.follow(entry) }
            .accessibilityAction(named: "Show in its section") { model.follow(entry) }
    }

    @ViewBuilder
    private func content(_ entry: SettingsEntry, _ style: PanelStyle) -> some View {
        if case .setting(let target) = entry.lead, let row = target.row {
            if row == .keys, let line = KeyTable.line(target.item) {
                KeyLineView(model: model, line: line)
            } else if target.item == nil, !row.isLong {
                SettingsRowView(model: model, row: row)
            } else {
                summary(entry, hint: target.item == nil ? row.hint : entry.details, style)
            }
        } else {
            summary(entry, hint: entry.details, style)
        }
    }

    private func summary(
        _ entry: SettingsEntry, hint: String?, _ style: PanelStyle
    ) -> some View {
        RowLine(style: style) {
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.name)
                if let hint, !hint.isEmpty { Text(hint).noteText(style) }
            }
        } control: {
            Button(entry.target == nil ? "Open" : "Show") { model.follow(entry) }
                .buttonStyle(SettingsLook.button(style))
                .accessibilityLabel("\(entry.target == nil ? "Open" : "Show") \(entry.name)")
        }
        .rowShape(style)
    }
}

extension SettingsRow {
    // A row that fills a good part of its page, so a search only names it. The git identity, the
    // saved copies and the button that removes the copies are drawn as one.
    var isLong: Bool {
        switch self {
        case .slash, .keys, .live, .skills, .explain, .modules(.installed), .modules(.slack),
            .modules(.developerMode), .reviews(.identity), .reviews(.savedCopies),
            .reviews(.removeClones), .dailyUpdate(.areas), .dailyUpdate(.examples),
            .dailyUpdate(.format), .dailyUpdate(.tools):
            true
        case .general, .reviews, .dailyUpdate, .connections, .modules, .updates: false
        }
    }
}
