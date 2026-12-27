// The code of a review, as the review window fills it and hears from it. CodeView draws it.
import BifrostReviews
import SwiftUI

package struct DiffShown {
    package var layout: DiffLayout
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
    // The lines you're writing about.
    package var picked: [FindingPlace]
    // The lines the agent's findings are about, and those of the conversations and your comments,
    // each with its card under it.
    package var agents: [FindingPlace]
    package var comments: [FindingPlace]
    // For the menus of the selection.
    package var actions: CodeActions
    // Under the last file.
    package var foot: AnyView?
    // Without it there's no + beside the line under the pointer.
    package var takesComments: Bool

    package init(
        layout: DiffLayout = .unified, comparison: UUID, files: [FileShown],
        cards: [CardPlace] = [], matches: [LineMatch] = [], match: LineMatch? = nil,
        header: @escaping (String) -> AnyView, card: @escaping (String) -> AnyView,
        picked: [FindingPlace] = [], agents: [FindingPlace] = [], comments: [FindingPlace] = [],
        actions: CodeActions = CodeActions(), foot: AnyView? = nil,
        takesComments: Bool = true
    ) {
        self.layout = layout
        self.comparison = comparison
        self.files = files
        self.cards = cards
        self.matches = matches
        self.match = match
        self.header = header
        self.card = card
        self.picked = picked
        self.agents = agents
        self.comments = comments
        self.actions = actions
        self.foot = foot
        self.takesComments = takesComments
    }
}

package struct FileShown: Equatable {
    package var path: String
    // The path of the left side, when that's another one.
    package var oldPath: String?
    package var folded: Bool
    // The gaps that are open, in new lines.
    package var opened: [Range<Int>]
    // nil: "Loading".
    package var diff: FileDiff?

    package init(
        path: String, oldPath: String? = nil, folded: Bool = false, opened: [Range<Int>] = [],
        diff: FileDiff? = nil
    ) {
        self.path = path
        self.oldPath = oldPath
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
        case file(String)
        case lines(FindingPlace)
    }

    package let id: UUID
    package let to: Target
    package let takesFocus: Bool
    // The one under the lines that it's really about (CardPlace.id), which has to be there to read.
    package let card: String?

    package init(id: UUID = UUID(), to: Target, takesFocus: Bool, card: String? = nil) {
        self.id = id
        self.to = to
        self.takesFocus = takesFocus
        self.card = card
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
        CodeArea(shown: shown, jump: jump, tell: tell)
    }
}

// The size of the code in points, from the window.
extension EnvironmentValues {
    @Entry package var codeSize: Double = 12
}
