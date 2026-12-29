// Which lines of the list of Selected Item a body shows, and where they are on the screen. While
// somebody points at the list or has scrolled it, nothing in it moves, except that new lines come
// in above (docs/behaviour/actions.md, "What runs and what happened").
import AppKit
import SwiftUI

@MainActor
@Observable
final class ListReader {
    // Where a line is in what scrolls, and how many lines there are.
    struct Place: Equatable {
        var top: Double
        var bottom: Double
        var lines: Int
    }

    nonisolated static let space = "list"

    // Somebody's at the list.
    private(set) var isHeld = false
    @ObservationIgnored private(set) var session: String?
    @ObservationIgnored private(set) var shown = ActivityPart()
    @ObservationIgnored var isPointed = false { didSet { hold() } }
    // How far it's scrolled, in points.
    @ObservationIgnored var offset = 0.0 { didSet { hold() } }
    // A view in what scrolls.
    @ObservationIgnored weak var scrolled: NSView?
    // The number of lines that the scroll is right for.
    @ObservationIgnored private var kept: Int?

    // The first line is a little lower than the top.
    private var isScrolled: Bool { offset > 8 }

    private func hold() {
        if !isScrolled { kept = nil }
        let isHeld = isPointed || isScrolled
        if isHeld != self.isHeld { self.isHeld = isHeld }
    }

    // The lines to show, out of the newest ones and the ones that are there.
    func list(_ newest: ActivityPart, of session: String) -> ActivityPart {
        isHeld && session == self.session ? newest.holding(shown) : newest
    }

    func show(_ list: ActivityPart, of session: String) {
        (self.session, shown) = (session, list)
    }

    // A line has another place. When that's because there are more of them, the one at the top of
    // what you see stays there, and the others with it.
    func moved(from old: Place, to new: Place) {
        guard old.lines != new.lines, kept != new.lines, isScrolled,
            (old.top..<old.bottom).contains(offset)
        else { return }
        kept = new.lines
        scroll(by: new.bottom - old.bottom)
    }

    // What's above the list got that much higher.
    func keep(_ difference: Double) {
        if isScrolled { scroll(by: difference) }
    }

    // At once and by AppKit, as SwiftUI keeps a scroll for later and can undo somebody's own.
    private func scroll(by difference: Double) {
        guard difference != 0, let view = scrolled?.enclosingScrollView else { return }
        let clip = view.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY + difference, 0)))
        view.reflectScrolledClipView(clip)
    }
}

// Gives a view in what scrolls, for the scroll view around it.
struct ScrolledView: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView { Place(found: found) }
    func updateNSView(_ view: NSView, context: Context) {}

    // It says so when it comes into the window, as SwiftUI can still update the one of the session
    // before after it has made this one.
    private final class Place: NSView {
        private let found: (NSView) -> Void

        init(found: @escaping (NSView) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { found(self) }
        }
    }
}
