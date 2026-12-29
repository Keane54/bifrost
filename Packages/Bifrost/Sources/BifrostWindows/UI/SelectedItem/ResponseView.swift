// The last response of a session in Selected Item (docs/behaviour/actions.md, "The last response"):
// Markdown, drawn by the same view as in the PR Workspace, and which one shows while somebody's
// reading.
import AppKit
import BifrostLook
import SwiftUI

// It's only made again for another response, however often the list of sessions changes.
struct ResponseView: View, @MainActor Equatable {
    let response: ResponseText
    let style: PanelStyle
    // Opens the session, as that has the rest of a long response.
    let open: () -> Void

    static func == (one: Self, two: Self) -> Bool {
        one.response == two.response && one.style.metrics == two.style.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(WritingLook.space)) {
            Prose(response.text, label: "Last response", panel: style.metrics)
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

// Which response a body shows. One that comes in while somebody's reading the last one waits until
// they ask for it, so nothing moves.
@MainActor
@Observable
final class ResponseReader {
    private var session: String?
    private var shown: ResponseText?
    // How far the response is scrolled, in points.
    @ObservationIgnored var offset = 0.0
    // A view in what scrolls.
    @ObservationIgnored weak var scrolled: NSView?
    // Something in the response is selected.
    @ObservationIgnored var hasSelection: () -> Bool = { false }

    private var isReading: Bool { offset > 8 || hasSelection() }

    // The one to show, out of the newest one and the one that's there.
    func response(_ newest: ResponseText?, of session: String) -> ResponseText? {
        guard session == self.session, let shown, let newest, shown.at != newest.at else {
            return newest
        }
        return shown
    }

    // Another response or another session came in. The result is true when what shows is new.
    func take(_ newest: ResponseText?, of session: String) -> Bool {
        let isNew = session != self.session || newest?.at != shown?.at
        if session == self.session, shown != nil, newest != nil, isNew, isReading { return false }
        (self.session, shown) = (session, newest)
        return isNew
    }

    // The button "New response".
    func showNewest(_ newest: ResponseText?) { shown = newest }

    // What's above the text got that much higher. Somebody at the very top stays there.
    func keep(_ difference: Double) {
        if isReading { scroll { $0 + difference } }
    }

    func toTop() { scroll { _ in 0 } }

    // At once and by AppKit, as SwiftUI keeps a scroll for later and can undo somebody's own.
    private func scroll(_ place: (Double) -> Double) {
        guard let view = scrolled?.enclosingScrollView else { return }
        let clip = view.contentView
        let y = max(place(clip.bounds.minY), 0)
        guard y != clip.bounds.minY else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        view.reflectScrolledClipView(clip)
    }
}

// Gives the reader the scroll view that this is in.
struct ScrolledView: NSViewRepresentable {
    let reader: ResponseReader

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { reader.scrolled = view }
}
