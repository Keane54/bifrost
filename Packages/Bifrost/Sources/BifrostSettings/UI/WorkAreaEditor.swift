// The Work areas row of Settings > Daily update (docs/behaviour/daily-update.md, "Settings > Daily
// update"): one box for each work area with On, the name, the channel, Remove, "Which work goes
// here" and "Takes all other work". Add work area adds an area with a free name ("Work area 2"),
// which the user then changes, so each area in the settings file has a name. Each change saves
// through the section (DailyUpdateSection.commit), so a refusal shows on the row: an empty name,
// a text over its limit, an eleventh area, or a second area that takes all other work. Remove
// takes the area away at once, and Undo puts it back as it was.
import BifrostDailyUpdate
import BifrostLook
import Foundation
import SwiftUI

// A removed work area or example and the place it had. The edit that takes it out fills it in, so
// it's as it was in the settings by then.
package final class RemovedItem<Item> {
    var item: Item?
    var index = 0
}

extension DailyUpdateSection {
    // Add a new area at the end. At most DailySettings.maxAreas.
    @discardableResult
    package func addArea(id: String = UUID().uuidString) -> Task<Bool, Never>? {
        commit(.areas) { settings in
            settings.areas.append(DailyUpdateRows.newArea(after: settings.areas, id: id))
        }
    }

    // Remove the area. The edit of an open field ends first, so what was being typed in it is in
    // the area that Undo puts back. nil: refused.
    @discardableResult
    package func removeArea(_ id: String) -> Task<Bool, Never>? {
        model.endEditing()
        let removed = RemovedItem<WorkArea>()
        let saving = commit(.areas) { settings in
            guard let index = settings.areas.firstIndex(where: { $0.id == id }) else { return }
            removed.index = index
            removed.item = settings.areas.remove(at: index)
        }
        guard let saving else { return nil }
        for label in [DailyUpdateRows.nameLabel, DailyUpdateRows.channelLabel, ""] {
            model.giveUp(self.id(.areas), id + label)
        }
        return Task {
            guard await saving.value, removed.item != nil else { return false }
            model.removedArea = removed
            return true
        }
    }

    // Put the removed area back in its place. When that's refused, for example since another area
    // takes all other work by now, the row says why and Undo stays.
    @discardableResult
    package func undoRemoval() -> Task<Bool, Never>? {
        guard let removed = model.removedArea, let area = removed.item else { return nil }
        let saving = commit(.areas) { settings in
            guard !settings.areas.contains(where: { $0.id == area.id }) else { return }
            settings.areas.insert(area, at: min(removed.index, settings.areas.count))
        }
        guard let saving else { return nil }
        return Task {
            let ok = await saving.value
            if ok, model.removedArea === removed { model.removedArea = nil }
            return ok
        }
    }

    @discardableResult
    package func set(area id: String, on: Bool) -> Task<Bool, Never>? {
        commit(.areas) { settings in
            if let index = settings.areas.firstIndex(where: { $0.id == id }) {
                settings.areas[index].on = on
            }
        }
    }

    // Give the flag "takes all other work" to the area, or take it away. A second area with the
    // flag is refused.
    @discardableResult
    package func set(area id: String, takesRest on: Bool) -> Task<Bool, Never>? {
        if case .failure(let refusal) = DailyUpdateRows.settingTakesRest(daily.areas, id, on: on) {
            model.refuse(self.id(.areas), reason: refusal.message)
            return nil
        }
        return commit(.areas) { settings in
            if case .success(let areas) = DailyUpdateRows.settingTakesRest(
                settings.areas, id, on: on)
            {
                settings.areas = areas
            }
        }
    }

    // What a text field of an area saves.
    package func saveArea(
        _ id: String, _ field: WritableKeyPath<WorkArea, String>, _ text: String
    ) -> TextSave {
        textSave { settings in
            if let index = settings.areas.firstIndex(where: { $0.id == id }) {
                settings.areas[index][keyPath: field] = text
            }
        }
    }
}

struct WorkAreaEditor: View {
    let section: DailyUpdateSection
    let style: PanelStyle

    private var model: SettingsModel { section.model }

    var body: some View {
        let areas = section.daily.areas
        let row = section.id(.areas)
        SettingRow(model: model, row: row, label: DailyUpdateRow.areas.rawValue) {
            Button(DailyUpdateRows.addAreaButton) { section.addArea() }
                .buttonStyle(SettingsLook.button(style))
                .disabled(!section.canAddArea)
        } detail: {
            VStack(alignment: .leading, spacing: style.points(8)) {
                ForEach(areas) { area in
                    AreaBox(section: section, area: area, style: style)
                }
                if let area = model.removedArea?.item {
                    UndoLine(style: style, name: area.name) { section.undoRemoval() }
                }
            }
            .pageSides(style)
            .padding(.bottom, areas.isEmpty && model.removedArea == nil ? 0 : style.points(8))
        }
    }
}

// What was just removed, with the way back.
struct UndoLine: View {
    let style: PanelStyle
    let name: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: style.points(8)) {
            Text("Removed \(name).").foregroundStyle(SettingsLook.second)
            Button("Undo", action: undo)
                .buttonStyle(SettingsLook.button(style))
                .accessibilityLabel("Undo the removal of \(name)")
        }
    }
}

// The box of one work area.
private struct AreaBox: View {
    let section: DailyUpdateSection
    let area: WorkArea
    let style: PanelStyle

    var body: some View {
        let model = section.model
        let row = section.id(.areas)
        let id = area.id
        VStack(alignment: .leading, spacing: style.points(6)) {
            HStack(alignment: .bottom, spacing: style.points(8)) {
                caption("On") {
                    Toggle(
                        isOn: Binding(get: { area.on }, set: { section.set(area: id, on: $0) })
                    ) {
                        Text(area.on ? "On" : "Off")
                    }
                    .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
                    .fixedSize()
                }
                caption(DailyUpdateRows.nameLabel) {
                    DraftField(
                        model: model, row: row, label: DailyUpdateRows.nameLabel, saved: area.name,
                        width: 150, key: id
                    ) { section.saveArea(id, \.name, $0) }
                }
                caption(DailyUpdateRows.channelLabel) {
                    DraftField(
                        model: model, row: row, label: DailyUpdateRows.channelLabel,
                        saved: area.channel, width: 150, key: id
                    ) { section.saveArea(id, \.channel, $0) }
                }
                Spacer(minLength: 0)
                Button(DailyUpdateRows.removeButton) { section.removeArea(id) }
                    .buttonStyle(SettingsLook.button(style))
            }
            Text(DailyUpdateRows.descriptionLabel).foregroundStyle(SettingsLook.second)
            DraftArea(model: model, row: row, saved: area.description, lines: 2, key: id) {
                section.saveArea(id, \.description, $0)
            }
            Toggle(
                isOn: Binding(
                    get: { area.takesRest }, set: { section.set(area: id, takesRest: $0) })
            ) {
                Text(DailyUpdateRows.takesRestLabel)
            }
            .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
        }
        .padding(style.points(8))
        .overlay {
            Rectangle().strokeBorder(Look.hairline.color, lineWidth: style.points(1))
                .accessibilityHidden(true)
        }
    }

    // A small dim caption above a control.
    private func caption<Content: View>(
        _ text: String, @ViewBuilder _ content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: style.points(2)) {
            Text(text).foregroundStyle(SettingsLook.second)
            content()
        }
    }
}
