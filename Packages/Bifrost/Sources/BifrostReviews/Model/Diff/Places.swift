// Where something is in a diff (docs/behaviour/review-diff.md): one line, a part of one, or lines
// that are saved and have to outlive a push. None of them is ever a row number, as rows change with
// the layout and with what's folded.
import Foundation

// One line of a file, on one side. An unchanged line goes by its new side. The path is the file's
// new one on both sides, as GitHub has it, and the old one only for a deleted file.
package struct LinePlace: Sendable, Hashable {
    package var path: String
    package var side: DiffSide
    package var line: Int

    package init(path: String, side: DiffSide, line: Int) {
        self.path = path
        self.side = side
        self.line = line
    }
}

// A part of one line. The columns are UTF-16 offsets in the line without its ending, and a tab is
// one.
package struct LineMatch: Sendable, Hashable {
    package var at: LinePlace
    package var columns: Range<Int>

    package init(at: LinePlace, columns: Range<Int>) {
        self.at = at
        self.columns = columns
    }
}

// What find gives. notSearched has the files where some of the lines were left out, so no match
// never looks like a whole answer.
package struct FindAnswer: Sendable, Equatable {
    package let matches: [LineMatch]
    package let notSearched: [String]

    package init(matches: [LineMatch] = [], notSearched: [String] = []) {
        self.matches = matches
        self.notSearched = notSearched
    }
}

// Lines that are saved with a comment. The text says what they were, so a push can never move a
// comment to a line that only has the same number.
package struct Anchor: Sendable, Equatable {
    // The head the lines were read at.
    package var commit: CommitID
    // The merge base it was compared with. Old lines are lines of that one, and it can change while
    // the head stays, as when the pull request gets another target.
    package var base: CommitID
    package var place: FindingPlace
    // The lines without their endings, with a "\n" between them.
    package var text: String

    package init(commit: CommitID, base: CommitID, place: FindingPlace, text: String) {
        self.commit = commit
        self.base = base
        self.place = place
        self.text = text
    }
}

// A file you've viewed, as it was at that moment: its two blobs, their modes and the path it was
// moved from. The mark holds while the file still has all five (ChangedFile.mark).
package struct ViewedMark: Sendable, Equatable {
    package let old: String?
    package let new: String?
    package let oldMode: String?
    package let newMode: String?
    package let oldPath: String?

    package init(
        old: String?, new: String?, oldMode: String? = nil, newMode: String? = nil,
        oldPath: String? = nil
    ) {
        self.old = old
        self.new = new
        self.oldMode = oldMode
        self.newMode = newMode
        self.oldPath = oldPath
    }
}
