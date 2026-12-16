import BifrostLook
import SwiftUI

// Heimdall's offer to clear a module's stored data, which it puts up after the user turned the
// module's slack-read off or disconnected Slack while the module had stored something: the
// heading with the module's id and where it came from, what it may have kept, and Keep and Clear
// data at the bottom. Only Heimdall puts it up, never a module, and nothing's cleared without
// the user's Clear data. Clear data isn't the default button, so Return clears nothing.
@MainActor
struct ClearDataView: View {
    // The texts the user approved with the plan on 2026-12-16.
    static let keep = "Keep"
    static let clear = "Clear data"

    static func heading(_ name: String) -> String { "Clear \(name)'s stored data?" }

    static func intro(_ name: String) -> String {
        "\(name) may have saved messages from Slack. Clearing deletes everything it stored, "
            + "settings included."
    }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let ask: ClearDataAsk
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        VStack(spacing: 0) {
            ScrollView {
                ClearDataDetails(
                    ask: ask, source: panels.shown(folder: ask.source), style: style
                )
                .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(Self.keep) { panels.answerClear(false, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(Self.clear) { panels.answerClear(true, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
            }
        }
    }
}

// Everything in a clear offer above its buttons. The module's name is its own text, so the line
// that holds it is clipped to its frame, as the heading is.
@MainActor
struct ClearDataDetails: View {
    let ask: ClearDataAsk
    // Where the module came from, as the panel shows it.
    let source: String
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: ClearDataView.heading(ask.moduleName), module: ask.module, source: source,
                style: style)
            Text(verbatim: ClearDataView.intro(ask.moduleName))
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
