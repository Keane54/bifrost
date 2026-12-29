// What a session said and what it asks, in the card of an Overview (docs/behaviour/overview.md,
// "The card"): Markdown, drawn by the same view as in the PR Workspace.
import BifrostLook
import BifrostSessions
import SwiftUI

// The last response. It's only made again for another one, however often the list of sessions
// changes.
struct ResponseView: View, @MainActor Equatable {
    let response: ResponseText
    let style: PanelStyle
    var isQuiet = false
    // Opens the session, as that has the rest of a long response.
    let open: () -> Void

    static func == (one: Self, two: Self) -> Bool {
        one.response == two.response && one.isQuiet == two.isQuiet
            && one.style.metrics == two.style.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(WritingLook.space)) {
            Prose(
                response.text, isQuiet: isQuiet, label: "Last response", panel: style.metrics)
            if response.isCut {
                Button("Open the session for the rest", action: open)
                    .buttonStyle(QuietLink(isUnderlined: true))
                    .font(style.font(.name))
                    .focusable(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Which response the card shows. One that comes in while somebody's reading the last one, so once
// they've scrolled or selected some of it, waits until they ask for it.
@MainActor
@Observable
final class ResponseReader {
    private var session: String?
    private var shown: ResponseText?
    // A view in what scrolls.
    @ObservationIgnored weak var scrolled: NSView?

    // The one to show, out of the newest one and the one that's there.
    func response(_ newest: ResponseText?, of session: String) -> ResponseText? {
        guard session == self.session, let shown, let newest, shown.at != newest.at else {
            return newest
        }
        return shown
    }

    // There's another one, or another session. shows is false while the card has something else.
    func take(_ newest: ResponseText?, of session: String, shows: Bool) {
        if shows, isReading, session == self.session, shown != nil, newest != nil { return }
        (self.session, shown) = (session, newest)
    }

    func showNewest(_ newest: ResponseText?) {
        shown = newest
        guard let view = scrolled?.enclosingScrollView else { return }
        view.contentView.scroll(to: .zero)
        view.reflectScrolledClipView(view.contentView)
    }

    private var isReading: Bool {
        guard let view = scrolled?.enclosingScrollView else { return false }
        if view.contentView.bounds.minY > 8 { return true }
        let text = view.window?.firstResponder as? NSTextView
        return text.map { $0.isDescendant(of: view) && $0.selectedRange().length > 0 } ?? false
    }
}

// One question with its choices. One in ordinary words is part of a response, so it's Markdown as
// well.
struct QuestionView: View {
    let question: SessionQuestion
    let style: PanelStyle

    var body: some View {
        // SwiftUI asks for the place of the dash outside the main actor.
        let middle = style.points(4)
        VStack(alignment: .leading, spacing: 0) {
            Prose(question.text, label: "Question", panel: style.metrics)
            ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                HStack(alignment: .firstTextBaseline, spacing: style.points(9)) {
                    SoftLook.second.color
                        .frame(width: style.points(5), height: 1)
                        .alignmentGuide(.firstTextBaseline) { _ in middle }
                        .accessibilityHidden(true)
                    Text(verbatim: choice)
                        .font(style.font(.prose)).tracking(0)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, style.points(index == 0 ? 7 : 5))
            }
        }
    }
}
