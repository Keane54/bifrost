// The rows of Settings > Appearance about the Overview (docs/behaviour/settings.md, "Where each row
// lives"), and the box of the small Bifrost that shows what they do.
import BifrostLayout
import BifrostLook
import SwiftUI

extension GeneralSection {
    package static let styleChoices = [
        RowChoice(OverviewStyle.tiles, "Live tiles"), RowChoice(.tabs, "Folder tabs"),
    ]
    package static let positionChoices = [
        RowChoice(TabsPosition.top, "Top"), RowChoice(.side, "Side"),
    ]
    package static let sizeChoices = [
        RowChoice(TabsSize.standard, "Standard"), RowChoice(.compact, "Compact"),
    ]

    static func text<Value>(of value: Value, in choices: [RowChoice<Value>]) -> String {
        choices.first { $0.value == value }?.text ?? ""
    }

    @ViewBuilder
    func overviewRow(_ row: GeneralRow) -> some View {
        switch row {
        case .overviewStyle: choiceRow(row, \.overview.style, Self.styleChoices)
        case .overviewPosition: choiceRow(row, \.overview.position, Self.positionChoices)
        case .overviewSize: choiceRow(row, \.overview.size, Self.sizeChoices)
        default: EmptyView()
        }
    }

    private func choiceRow<Value>(
        _ row: GeneralRow, _ setting: WritableKeyPath<Settings, Value>,
        _ choices: [RowChoice<Value>]
    ) -> some View {
        SettingRow(model: model, row: .general(row), label: row.rawValue) {
            ChoiceButtons(
                model: model, label: row.rawValue, value: model.store.settings[keyPath: setting],
                choices: choices, choose: { choose($0, for: row, setting) })
        }
    }

    @discardableResult
    package func choose<Value>(
        _ value: Value, for row: GeneralRow, _ setting: WritableKeyPath<Settings, Value>
    ) -> Task<Bool, Never> {
        model.save(.general(row)) { $0[keyPath: setting] = value }
    }
}

struct LayoutPreviewBox: View {
    let model: SettingsModel
    // The points it may take, with the space over and under it.
    let room: Double
    let preview: @MainActor (LayoutMode, Settings) -> AnyView

    private static let height = 322.0
    private static let (over, under) = (14.0, 12.0)

    var body: some View {
        let style = PanelStyle(model)
        let height = min(
            style.points(Self.height), room - style.points(Self.over + Self.under))
        preview(model.links.layoutMode(), model.store.settings)
            .frame(maxWidth: style.points(SettingsLook.pageWidth - 2 * SettingsLook.inset))
            .frame(height: max(0, height))
            .border(Look.controlEdge.color, width: style.points(1))
            .padding(.top, style.points(Self.over))
            .padding(.bottom, style.points(Self.under))
            .pageSides(style)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
