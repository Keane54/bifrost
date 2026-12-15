import BifrostLook
import SwiftUI

// The confirm of a module's link in Heimdall's panel: the heading with the module's id and where
// it came from, the line that says which module wants to open it, the whole URL, wrapped and
// selectable and never cut, and the host it goes to under it, so the user sees everything the
// link carries before it leaves. Open link isn't the default button, so Return opens nothing.
@MainActor
struct LinkConfirmView: View {
    // The texts the user approved with the plan on 2026-12-09.
    static let heading = "Open this link?"
    static let open = "Open link"
    static let cancel = "Cancel"

    static func intro(_ name: String) -> String {
        "\(name) wants to open this link in your browser."
    }

    static func host(_ host: String) -> String { "It goes to \(host)." }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let ask: LinkAsk
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        VStack(spacing: 0) {
            ScrollView {
                LinkConfirmDetails(
                    ask: ask, source: panels.shown(folder: ask.source), style: style
                )
                .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(Self.cancel) { panels.answerLink(false, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(Self.open) { panels.answerLink(true, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
            }
        }
    }
}

// Everything in a link confirm above its buttons.
@MainActor
struct LinkConfirmDetails: View {
    let ask: LinkAsk
    // Where the module came from, as the panel shows it.
    let source: String
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: LinkConfirmView.heading, module: ask.module, source: source, style: style)
            Text(verbatim: LinkConfirmView.intro(ask.moduleName))
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
            // The link rule only takes plain ASCII, so the URL can't hide anything, and it wraps
            // at any character rather than being cut.
            Text(verbatim: ask.url.absoluteString)
                .font(style.font(12, weight: .semibold))
                .foregroundStyle(ThemeTokens.textStrong.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(style.points(8))
                .overlay {
                    Rectangle()
                        .strokeBorder(
                            ThemeTokens.textStrong.opacity(0.2).color, lineWidth: style.points(1))
                        .accessibilityHidden(true)
                }
            if let host = LinkRule.host(of: ask.url) {
                Text(verbatim: LinkConfirmView.host(host))
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Heimdall's notice that it didn't open a module's link, as it looked like it held a secret,
// with the module's name under the heading and OK to close it.
@MainActor
struct LinkRefusedView: View {
    // The texts the user approved with the plan on 2026-12-09, "token or key" on 2026-12-10.
    static let heading = "Bifrost didn't open this link"
    static let why =
        "It holds something that looks like a token or key, so it stays on your Mac."
    static let ok = "OK"

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let moduleName: String
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        VStack(spacing: 0) {
            ScrollView {
                LinkRefusedDetails(moduleName: moduleName, style: style)
                    .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                Button(Self.ok) { panels.answerLink(false, item: item) }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
            }
        }
    }
}

// Everything in the refused link's notice above its button.
@MainActor
struct LinkRefusedDetails: View {
    let moduleName: String
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(10)) {
            VStack(alignment: .leading, spacing: style.points(4)) {
                Text(verbatim: LinkRefusedView.heading)
                    .font(style.font(13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: moduleName)
                    .foregroundStyle(style.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .clipped()
            }
            Text(verbatim: LinkRefusedView.why)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
