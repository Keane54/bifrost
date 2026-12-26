// Slash commands in Settings (docs/behaviour/settings.md, "The slash list"): the list of the slash
// commands that the Slash commands menu of a session shows, with Move up, Move down and Remove for
// each command, and the field for a new command. Each change saves through the model
// (SettingsModel.save), so the save tracker counts it and a refusal shows on its row.
//
// The list and the field are two rows of the save tracker. The field holds a draft: Enter and Add
// save it at once, and closing Settings saves it too. A refused command shows its reason on the row
// of the field, so a good save of the list, for example Move up, does not clear that reason.
import BifrostLook
import SwiftUI

package struct SlashSection: View {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    // The row of the list.
    nonisolated package static let listRow = SettingsRowID(.slash, "list")
    // The row of the field for a new command.
    nonisolated package static let newRow = SettingsRowID(.slash, "new")
    // The ID of the draft of the field.
    nonisolated package static let draftID = 1

    nonisolated package static let intro =
        "These commands show in the Slash commands menu of a session. Put the ones you use most "
        + "at the top."
    nonisolated package static let emptyText = "No commands yet."
    nonisolated package static let fieldLabel = "New slash command"
    nonisolated package static let placeholder = "/command"

    // MARK: - The changes

    // Move the command up (-1) or down (1). The edit finds the command in the newest list, so an
    // earlier save that changed the list does not move another command.
    @discardableResult
    package func move(_ command: String, by step: Int) -> Task<Bool, Never> {
        model.save(Self.listRow) { settings in
            guard let index = settings.slashCommands.firstIndex(of: command) else { return }
            settings.slashCommands = SlashList.move(settings.slashCommands, at: index, by: step)
        }
    }

    @discardableResult
    package func remove(_ command: String) -> Task<Bool, Never> {
        model.save(Self.listRow) { settings in
            guard let index = settings.slashCommands.firstIndex(of: command) else { return }
            settings.slashCommands = SlashList.remove(settings.slashCommands, at: index)
        }
    }

    // The user changed the text of the field.
    package func edit(_ text: String) {
        model.editDraft(Self.draftID, row: Self.newRow, text: text, save: Self.draftSave(model))
    }

    // Enter or Add: save the text of the field now. nil: the field has nothing to save, its save
    // runs, or the command is refused before a save starts (SettingsModel.saveDraft(_:)).
    @discardableResult
    package func add() -> Task<Bool, Never>? {
        model.saveDraft(Self.draftID)
    }

    // What the text of the field saves: the trimmed command at the end of the list, or the
    // reason of SlashList.add for the list of now. The edit adds the command to the newest list.
    // When an earlier save gave that list the command, or filled it, the check of the settings
    // refuses the edit (Settings.validated()), so the command is never in the list two times.
    package static func draftSave(_ model: SettingsModel) -> (String) -> TextSave {
        { [store = model.store] text in
            switch SlashList.add(store.settings.slashCommands, text) {
            case .failure(let refusal):
                return .refused(refusal.message)
            case .success(let list):
                let command = list.last ?? text
                return .edit { $0.slashCommands.append(command) }
            }
        }
    }

    // MARK: - The view

    package var body: some View {
        let style = PanelStyle(model)
        let list = model.store.settings.slashCommands
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.intro).pageNote(style)
            ForEach(list, id: \.self) { command in
                commandRow(command, list: list, style)
            }
            if list.isEmpty {
                Text(Self.emptyText)
                    .noteText(style)
                    .pageSides(style)
                    .padding(.vertical, style.points(4))
            }
            ErrorLine(model: model, row: Self.listRow)
            field(full: list.count >= SettingsText.maxSlashCommands, style)
            ErrorLine(model: model, row: Self.newRow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // One command with its three buttons. The first command cannot move up, and the last one
    // cannot move down.
    private func commandRow(_ command: String, list: [String], _ style: PanelStyle)
        -> some View
    {
        let index = list.firstIndex(of: command)
        return HStack(spacing: style.points(4)) {
            Text(command)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            moveButton("chevron.up", "Move up", style) { move(command, by: -1) }
                .disabled(index == list.startIndex)
            moveButton("chevron.down", "Move down", style) { move(command, by: 1) }
                .disabled(index == list.endIndex - 1)
            SettingsIconButton(style: style, icon: .x, label: "Remove") { remove(command) }
        }
        .pageSides(style)
        .frame(minHeight: style.points(SettingsLook.keyRow))
        .rowShape(style)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(command)
        .preference(key: SettingRowLabels.self, value: [command])
        .arrival(.slash, item: command)
    }

    // There's no arrow up among the icons of Bifrost, so both are the system's.
    private func moveButton(
        _ symbol: String, _ label: String, _ style: PanelStyle, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: style.points(10), weight: .semibold))
                .frame(width: style.points(24), height: style.points(24))
        }
        .buttonStyle(
            IconButtonStyle(
                style: style, colour: SettingsLook.second, hoverColour: SettingsLook.title,
                hoverFill: Look.hover.color)
        )
        .accessibilityLabel(label)
        .background(TipAnchor(text: label, side: .top))
    }

    // The field for a new command, with Add. Enter adds too. While the close waits, the field and
    // Add are off. Add is off when the list is full.
    private func field(full: Bool, _ style: PanelStyle) -> some View {
        HStack(spacing: style.points(8)) {
            SettingsTextField(
                style: style, width: 280, text: { model.draftText(Self.draftID) },
                label: Self.fieldLabel, placeholder: Self.placeholder,
                isWrong: model.error(of: Self.newRow) != nil, enabled: !model.isSaving,
                onChange: { edit($0) }, onEnter: { add() },
                onEscape: { !$0 && model.giveUpDraft(Self.draftID) })
            Button("Add") { add() }
                .buttonStyle(SettingsLook.button(style))
                .disabled(model.isSaving || full)
        }
        .pageSides(style)
        .padding(.vertical, style.points(8))
    }
}
