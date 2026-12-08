import BifrostLook
import SwiftUI

// A module's Discuss request in Heimdall's panel: the heading, then everything the module wrote
// (its title and cards) in one dashed box under a caption that says it's the module's and doesn't
// go to the session, then the user's prompt, which always starts empty, and the folder they
// choose. Start session stays off until there's a prompt and a folder, and while a start is under
// way a spinner shows by the buttons and every control is off.
@MainActor
struct DiscussView: View {
    // The texts the user approved with the mockup on 2026-12-01.
    static let caption =
        "From the module. These aren't sent with your prompt, so copy what you need."
    static let copy = "Copy"
    static let copied = "Copied"
    static let promptLabel = "Your prompt"
    static let promptPlaceholder = "Only what you write here goes to the session."
    static let folderLabel = "Folder"
    static let chooseButton = "Choose\u{2026}"
    static let noFolder = "No folder chosen"
    static let start = "Start session"
    static let cancel = "Cancel"

    static func heading(_ name: String) -> String { "\(name) suggests a session" }

    let panels: HeimdallPanels
    let item: DeskItem.ID
    let ask: DiscussAsk
    let style: PanelStyle

    var body: some View {
        let panels = self.panels
        let item = self.item
        let starting = panels.form(for: item).starting
        VStack(spacing: 0) {
            ScrollView {
                DiscussDetails(panels: panels, item: item, ask: ask, style: style)
                    .padding(style.points(12))
            }
            HeimdallFooter(style: style) {
                if starting { ProgressView().controlSize(.small) }
                Button(Self.cancel) { panels.cancel(item: item) }
                    .buttonStyle(DialogButtonStyle(style: style))
                    .disabled(starting)
                Button(Self.start) { Task { await panels.start(item: item) } }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
                    .disabled(!panels.canStart(item: item))
            }
        }
    }
}

// Everything in a Discuss request above its buttons.
@MainActor
struct DiscussDetails: View {
    let panels: HeimdallPanels
    let item: DeskItem.ID
    let ask: DiscussAsk
    let style: PanelStyle

    var body: some View {
        let form = panels.form(for: item)
        VStack(alignment: .leading, spacing: style.points(10)) {
            HeimdallHeading(
                text: DiscussView.heading(ask.moduleName), module: ask.module,
                source: panels.shown(folder: ask.source), style: style)
            moduleBox(copied: form.copied)
            VStack(alignment: .leading, spacing: style.points(4)) {
                Text(verbatim: DiscussView.promptLabel).foregroundStyle(style.dim)
                PromptBox(panels: panels, item: item, prompt: form.prompt, style: style)
            }
            folderGroup(form)
        }
        .disabled(form.starting)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // The module's title and cards in a dashed box, under the caption.
    private func moduleBox(copied: Int?) -> some View {
        let panels = self.panels
        let item = self.item
        return VStack(alignment: .leading, spacing: style.points(8)) {
            Text(verbatim: DiscussView.caption)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: ask.request.title)
                .font(style.font(12, weight: .semibold))
                .foregroundStyle(ThemeTokens.textStrong.color)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
            ForEach(Array(ask.request.cards.enumerated()), id: \.offset) { index, card in
                CardBox(card: card, copied: copied == index, style: style) {
                    panels.copy(card: index, item: item)
                }
            }
        }
        .padding(style.points(8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            Rectangle()
                .strokeBorder(
                    ThemeTokens.textStrong.opacity(0.2).color,
                    style: StrokeStyle(
                        lineWidth: style.points(1), dash: [style.points(3), style.points(3)]))
                .accessibilityHidden(true)
        }
    }

    // The folder label, Choose… with the chosen folder or "No folder chosen", and the line a
    // start that didn't go leaves under them until the next folder.
    private func folderGroup(_ form: DiscussForm) -> some View {
        let panels = self.panels
        let item = self.item
        let folder = form.folder.map { panels.shown(folder: $0.path(percentEncoded: false)) }
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: DiscussView.folderLabel)
                .foregroundStyle(style.dim)
                .padding(.bottom, style.points(4))
            HStack(spacing: style.points(8)) {
                Button(DiscussView.chooseButton) { Task { await panels.choose(item: item) } }
                    .buttonStyle(DialogButtonStyle(style: style))
                Text(verbatim: folder ?? DiscussView.noFolder)
                    .foregroundStyle(folder == nil ? style.dim : ThemeTokens.text.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .clipped()
            }
            if let problem = form.problem {
                ErrorLineView(text: problem, metrics: style.metrics, close: nil)
                    .padding(.bottom, style.points(3))
                    .padding(.horizontal, style.points(-4))
                    .padding(.top, style.points(6))
            }
        }
    }
}

// One card: its label and Copy, which reads Copied once it's the card copied last, and its text
// as the module gave it. A long text scrolls inside the card after about eight lines. The label
// and the text are clipped to their frames, so neither can paint over the rest of the panel.
private struct CardBox: View {
    let card: DiscussCard
    let copied: Bool
    let style: PanelStyle
    let copy: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            HStack(spacing: style.points(8)) {
                Text(verbatim: card.label)
                    .foregroundStyle(style.dim)
                    .clipped()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? DiscussView.copied : DiscussView.copy, action: copy)
                    .buttonStyle(DialogButtonStyle(style: style))
            }
            CardText(text: card.text, style: style)
        }
        .padding(.horizontal, style.points(8))
        .padding(.vertical, style.points(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ThemeTokens.textStrong.opacity(0.02).color)
        .overlay {
            Rectangle().strokeBorder(style.edge, lineWidth: style.points(1))
                .accessibilityHidden(true)
        }
    }
}

// A card's text, which only gets a scroll view of its own once it's taller than eight lines.
private struct CardText: View {
    static let lines = 8.0

    let text: String
    let style: PanelStyle
    @State private var height: CGFloat = 0

    var body: some View {
        let most = style.points(Self.lines * 16)
        if height > most {
            ScrollView { content }.frame(height: most)
        } else {
            content
        }
    }

    private var content: some View {
        Text(verbatim: text)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

// The prompt: an editor on the background colour with an edge that's lighter while it has the
// focus, and the placeholder while it's empty. Each change goes through the panel, which keeps
// the prompt without the characters that show nothing.
private struct PromptBox: View {
    let panels: HeimdallPanels
    let item: DeskItem.ID
    let prompt: String
    let style: PanelStyle
    @FocusState private var focused: Bool

    var body: some View {
        let panels = self.panels
        let item = self.item
        TextEditor(
            text: Binding(get: { prompt }, set: { panels.setPrompt($0, item: item) })
        )
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
        .scrollContentBackground(.hidden)
        .focused($focused)
        .frame(height: style.points(64))
        .padding(.horizontal, style.points(1))
        .padding(.vertical, style.points(4))
        .background(ThemeTokens.bg.color)
        .overlay(alignment: .topLeading) {
            if prompt.isEmpty {
                Text(verbatim: DiscussView.promptPlaceholder)
                    .foregroundStyle(style.dim)
                    .padding(.horizontal, style.points(6))
                    .padding(.vertical, style.points(4))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            Rectangle()
                .strokeBorder(focused ? style.focusEdge : style.edge, lineWidth: style.points(1))
                .accessibilityHidden(true)
        }
    }
}
