import BifrostFoundation
import BifrostLook
import BifrostSessions
import SwiftUI

// Heimdall's channel picker for a module's slack-read: the heading with the module's id and where
// it came from, what the module can read, a word on how slowly Slack lets Bifrost's own app read,
// then the name of the workspace, the search, the count and its public channels, each on one line
// with # in front, and Cancel and Save at the bottom. The list loads as the picker shows, and again
// once Slack connects, so a user who went to Settings to connect comes back to a list. Only
// Heimdall puts it up, never a module.
@MainActor
struct ChannelPickerView: View {
    // The texts the user approved with the plan on 2026-12-09.
    static let save = "Save"
    static let cancel = "Cancel"
    static let search = "Search channels"
    static let ownAppHint =
        "Until Bifrost is on the Slack Marketplace, Slack lets it read one channel a minute, so a "
        + "few channels work best."
    static let loading = "Loading your channels\u{2026}"
    static let failed =
        "Bifrost couldn't load your channels from Slack, so try again in a minute."
    static let tryAgain = "Try again"
    static let notConnected = "Connect Slack in Settings > Modules first."
    static let openSettings = "Open Settings"

    static func heading(_ name: String) -> String { "Choose channels for \(name)" }

    static func intro(_ name: String) -> String {
        "\(name) can read messages in the public channels you tick, and nothing else in Slack."
    }

    // The workspace the list is from, by its name on one line, or by its id when Slack gave no name
    // that shows, as a channel with no name goes by its own.
    static func workspace(_ workspace: SlackWorkspace) -> String {
        let name = withoutHiddenCharacters(cleanText(workspace.name)).trimmed()
        return "Workspace: \(name.isEmpty ? workspace.id : name)"
    }

    static func count(_ chosen: Int) -> String {
        "\(chosen) of \(ModuleRecord.mostChannels) chosen"
    }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let pick: ChannelPick
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        VStack(spacing: 0) {
            ScrollView {
                ChannelPickerDetails(panels: panels, item: item, pick: pick, style: style)
                    .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(Self.cancel) { panels.cancelPick(item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(Self.save) { panels.savePick(item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
                    .disabled(!panels.canSave(item: item))
            }
        }
    }
}

// Everything in the picker above its buttons. The hint only shows for Bifrost's own Slack app,
// as the user's own app reads at Slack's usual limits.
@MainActor
struct ChannelPickerDetails: View {
    let panels: HeimdallPanels
    let item: DeskItem.ID
    let pick: ChannelPick
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        let form = panels.channelForm(for: item)
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: ChannelPickerView.heading(pick.moduleName), module: pick.module,
                source: panels.shown(folder: pick.source), style: style)
            ModuleLine(text: ChannelPickerView.intro(pick.moduleName))
            if !pick.ownApp {
                Text(verbatim: ChannelPickerView.ownAppHint)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch form.list {
            case .loading:
                Text(verbatim: ChannelPickerView.loading).foregroundStyle(style.dim)
            case .failed:
                PickerProblem(
                    text: ChannelPickerView.failed, button: ChannelPickerView.tryAgain,
                    style: style
                ) { Task { await panels.loadChannels(item: item) } }
            case .notConnected:
                PickerProblem(
                    text: ChannelPickerView.notConnected, button: ChannelPickerView.openSettings,
                    style: style
                ) { panels.openSettings() }
            case .loaded(let choices):
                ChannelList(
                    panels: panels, item: item, form: form, workspace: choices.workspace,
                    style: style)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: panels.slackConnected) { await panels.loadChannels(item: item) }
    }
}

// Why there's no list, and the one button that does something about it.
private struct PickerProblem: View {
    let text: String
    let button: String
    let style: PanelStyle
    let action: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(6)) {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(DialogButtonStyle(style: style))
        }
    }
}

// The workspace, the search, how many channels are ticked out of 20, and the channels the search
// finds. Once 20 are ticked, the rest are off until one's unticked. Each name is Slack's, so it's
// clipped to its line and can't paint over the next one.
private struct ChannelList: View {
    let panels: HeimdallPanels
    let item: DeskItem.ID
    let form: ChannelForm
    let workspace: SlackWorkspace
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        let roomForMore = panels.canTickMore(item: item)
        VStack(alignment: .leading, spacing: style.points(6)) {
            Text(verbatim: ChannelPickerView.workspace(workspace))
                .lineLimit(1)
                .truncationMode(.tail)
                .clipped()
            SearchBox(text: form.search, style: style) { panels.setSearch($0, item: item) }
            Text(verbatim: ChannelPickerView.count(form.ticked.count))
                .foregroundStyle(style.dim)
            LazyVStack(alignment: .leading, spacing: style.points(2)) {
                ForEach(panels.channelRows(item: item)) { row in
                    Toggle(
                        isOn: Binding(
                            get: { row.ticked }, set: { _ in panels.toggle(row.id, item: item) })
                    ) {
                        Text(verbatim: row.label).clipped()
                    }
                    .toggleStyle(BifrostCheckboxStyle(metrics: style.metrics))
                    .disabled(!row.ticked && !roomForMore)
                }
            }
        }
    }
}

// The search field: plain text on the background colour, with an edge that's lighter while it
// has the focus, as the Discuss prompt has.
private struct SearchBox: View {
    let text: String
    let style: PanelStyle
    let change: @MainActor (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let change = self.change
        TextField(ChannelPickerView.search, text: Binding(get: { text }, set: { change($0) }))
            .textFieldStyle(.plain)
            .font(style.font)
            .foregroundStyle(ThemeTokens.text.color)
            .focused($focused)
            .padding(.horizontal, style.points(6))
            .padding(.vertical, style.points(4))
            .background(ThemeTokens.bg.color)
            .overlay {
                Rectangle()
                    .strokeBorder(
                        focused ? style.focusEdge : style.edge, lineWidth: style.points(1))
                    .accessibilityHidden(true)
            }
    }
}
