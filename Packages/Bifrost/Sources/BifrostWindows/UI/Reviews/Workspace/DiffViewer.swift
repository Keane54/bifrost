// The code of a review, as the review window fills it and hears from it. For now it's drawn as a
// plain list (DiffList). Whatever draws it later takes and tells exactly these things.
import BifrostReviews
import SwiftUI

package struct DiffShown {
    package var layout: DiffLayout
    package var wraps: Bool
    // Which comparison this is. The viewer only says it back (DiffEvent.drawn).
    package var comparison: UUID
    // In reading order.
    package var files: [FileShown]
    // Comments and boxes, under a line or under a file's header.
    package var cards: [CardPlace]
    package var matches: [LineMatch]
    package var match: LineMatch?
    // By path, and by the card's ID. They're only made near the screen.
    package var header: (String) -> AnyView
    package var card: (String) -> AnyView
    // After the last line of the selection.
    package var bar: AnyView?

    package init(
        layout: DiffLayout = .unified, wraps: Bool = false, comparison: UUID, files: [FileShown],
        cards: [CardPlace] = [], matches: [LineMatch] = [], match: LineMatch? = nil,
        header: @escaping (String) -> AnyView, card: @escaping (String) -> AnyView,
        bar: AnyView? = nil
    ) {
        self.layout = layout
        self.wraps = wraps
        self.comparison = comparison
        self.files = files
        self.cards = cards
        self.matches = matches
        self.match = match
        self.header = header
        self.card = card
        self.bar = bar
    }
}

package struct FileShown: Equatable {
    package var path: String
    package var folded: Bool
    // The gaps that are open, in new lines.
    package var opened: [Range<Int>]
    // nil: "Loading".
    package var diff: FileDiff?

    package init(
        path: String, folded: Bool = false, opened: [Range<Int>] = [], diff: FileDiff? = nil
    ) {
        self.path = path
        self.folded = folded
        self.opened = opened
        self.diff = diff
    }
}

package struct CardPlace: Hashable, Sendable {
    package var id: String
    package var path: String
    // nil: under the file's header.
    package var under: LinePlace?

    package init(id: String, path: String, under: LinePlace?) {
        self.id = id
        self.path = path
        self.under = under
    }
}

// Somewhere to go, once. Only a jump with a new ID moves the view.
package struct DiffJump: Equatable, Sendable {
    package enum Target: Equatable, Sendable {
        case file(String), lines(FindingPlace)
    }

    package let id: UUID
    package let to: Target
    package let takesFocus: Bool

    package init(id: UUID = UUID(), to: Target, takesFocus: Bool) {
        self.id = id
        self.to = to
        self.takesFocus = takesFocus
    }
}

package enum DiffEvent: Equatable, Sendable {
    case inSight(InSight)
    // The viewer needs its diff, before it comes into view.
    case needs(path: String)
    case moved(caret: LinePlace, selection: [FindingPlace])
    // The + or a line number.
    case pressed(FindingPlace)
    // A gap, in new lines.
    case open(path: String, lines: Range<Int>)
    // The first screen of code of that comparison is there.
    case drawn(comparison: UUID)
}

package struct DiffViewer: View {
    private let shown: DiffShown
    private let jump: DiffJump?
    private let tell: (DiffEvent) -> Void

    package init(_ shown: DiffShown, jump: DiffJump?, tell: @escaping (DiffEvent) -> Void) {
        self.shown = shown
        self.jump = jump
        self.tell = tell
    }

    package var body: some View {
        DiffList(shown: shown, jump: jump, tell: tell)
    }
}

// The size of the code in points, from the window.
extension EnvironmentValues {
    @Entry package var codeSize: Double = 12
}
