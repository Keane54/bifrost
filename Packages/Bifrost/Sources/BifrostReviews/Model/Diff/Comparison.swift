// What a pull request changes, as the review window shows it (docs/behaviour/review-diff.md):
// every file once, with the lines GitHub takes a comment on, and what the whole was worked out
// from. CloneReader makes it from Git alone, so there's one set of line numbers.
import Foundation

package enum ReviewScope: Sendable, Equatable {
    case all, sinceReview
}

// The pull request at the moment somebody asked, so an answer that comes late says which commit
// it's for.
package struct PRNow: Sendable, Equatable {
    package enum Merged: Sendable, Equatable {
        case no
        // The first parent of the merge commit, which is what the target was just before.
        case into(CommitID)
        case unknown
    }

    package let key: PRKey
    package let head: CommitID
    // The name of the target branch, and its newest commit.
    package let target: String
    package let tip: CommitID
    package let merged: Merged

    package init(
        key: PRKey, head: CommitID, target: String, tip: CommitID, merged: Merged = .no
    ) {
        self.key = key
        self.head = head
        self.target = target
        self.tip = tip
        self.merged = merged
    }

    // GitHub still has it at the same commits. The target goes on without a merged one.
    package func isStill(_ now: PRHead) -> Bool {
        guard head == now.read.head, target == now.read.baseRef else { return false }
        guard now.merged == .no, let newest = now.tip else { return true }
        return tip == newest
    }
}

// What a comparison was worked out from. The tip of a merged pull request is the merge commit's
// first parent, as the head is already in the target itself.
package struct FullBases: Sendable, Equatable {
    package let head: CommitID
    package let tip: CommitID
    // The target's name and every merge base. The first is where the diff starts.
    package let base: ReviewedBase

    package init(head: CommitID, tip: CommitID, base: ReviewedBase) {
        self.head = head
        self.tip = tip
        self.base = base
    }
}

// What the comparison can say about itself.
package enum ComparisonSays: Sendable, Equatable {
    case since, sinceWithoutTarget
    case noChanges, noNewCommits
    // The head is in its target already, so there's nothing left to merge.
    case empty
    // Everything's shown, as the reviewed version is gone or couldn't be compared.
    case versionGone, couldntCompare
    case all
}

// What became of the target since the review.
package enum TargetChange: Sendable, Equatable {
    case same
    case renamed(from: String, sameDiff: Bool)
    case rewritten
    case unknown

    // With nothing pushed, the diff is still the one it was.
    var hasSameDiff: Bool {
        switch self {
        case .same, .renamed(_, sameDiff: true): true
        case .renamed, .rewritten, .unknown: false
        }
    }
}

package enum FileKind: Sendable, Equatable {
    case text, binary, submodule
    // The bytes of the file itself, as only its pointer is in Git.
    case lfs(size: Int)
    case tooLarge(size: Int)
}

package enum FileState: Sendable, Equatable {
    package enum FullDiffReason: Sendable, Equatable {
        case notSeparated, targetChanged
    }

    case changed
    case fullDiff(FullDiffReason)
    case noLongerChanged
    case unchanged
}

// What a file is to Git, apart from its contents.
package enum FileMode: String, Sendable, Equatable {
    case file = "100644", executable = "100755", link = "120000", submodule = "160000"

    // nil for the zeros of a file that isn't there. Old repositories have a few other modes for an
    // ordinary file, such as 100664.
    init?(git mode: some StringProtocol) {
        if mode.allSatisfy({ $0 == "0" }) { return nil }
        self = FileMode(rawValue: String(mode)) ?? .file
    }
}

// A fact that no line shows, such as a script that's now executable. old is nil for a new file.
package struct ModeChange: Sendable, Equatable {
    package let old: FileMode?
    package let new: FileMode

    package init(old: FileMode?, new: FileMode) {
        self.old = old
        self.new = new
    }

    // nil when there's nothing to say: the mode is the same, or it's a new and ordinary file.
    static func between(_ old: FileMode?, _ new: FileMode?) -> ModeChange? {
        guard let new else { return nil }
        guard let old else {
            return new == .executable || new == .link ? ModeChange(old: nil, new: new) : nil
        }
        return old == new ? nil : ModeChange(old: old, new: new)
    }
}

package struct ChangedFile: Sendable, Equatable {
    package var path: String
    // The path it was moved from.
    package var oldPath: String?
    // The pull request's own two blobs, whatever the scope, or the two commits of a submodule. nil
    // when the file isn't there on that side.
    package var old: String?
    package var new: String?
    // Git's own modes, such as 100755. nil when the file isn't there on that side.
    package var oldMode: String?
    package var newMode: String?
    // The mode and the old path for what's on the screen: the pull request's own, or in Since
    // last review what changed since. They're the reason when a changed file has no lines.
    package var shownMode: ModeChange?
    package var shownOldPath: String?
    // What the list could tell. A file whose contents turn out too large says so in its FileDiff.
    package var kind: FileKind
    // Where GitHub takes a comment.
    package var hunks: [Hunk]
    package var state: FileState
    // Why it counts as generated, such as "Lockfile".
    package var generated: String?

    package init(
        path: String, oldPath: String? = nil, old: String?, new: String?,
        oldMode: String? = nil, newMode: String? = nil, kind: FileKind = .text, hunks: [Hunk] = [],
        state: FileState = .changed, generated: String? = nil
    ) {
        self.path = path
        self.oldPath = oldPath
        self.old = old
        self.new = new
        self.oldMode = oldMode
        self.newMode = newMode
        self.kind = kind
        self.hunks = hunks
        self.state = state
        self.generated = generated
        shownOldPath = oldPath
        shownMode = mode
    }
}

extension ChangedFile {
    package var mode: ModeChange? {
        ModeChange.between(
            oldMode.flatMap(FileMode.init(git:)), newMode.flatMap(FileMode.init(git:)))
    }

    // The mark you leave when you view the file as it is now. An older mark holds while it's equal.
    package var mark: ViewedMark {
        ViewedMark(old: old, new: new, oldMode: oldMode, newMode: newMode, oldPath: oldPath)
    }
}

// A file against how you viewed it.
package struct ViewedDiff: Sendable, Equatable {
    // Why it's the whole diff of the file, as what you viewed has the same contents.
    package enum WholeReason: Sendable, Equatable {
        // The target changed the file, so the diff is another one.
        case targetChanged
        case movedFromElsewhere, modeChanged
    }

    package let diff: FileDiff
    // nil: the diff has only what changed since you viewed the file.
    package let whole: WholeReason?
}

// One commit of the pull request, for reading it by itself.
package struct NewCommit: Sendable, Equatable, Identifiable {
    package let id: CommitID
    // What it's compared with. For a merge that's the branch as it was, so it shows everything the
    // merge brought in.
    package let parent: CommitID
    package var isMerge: Bool
    package var title: String
    package var author: String
    package var at: Date?

    package init(
        id: CommitID, parent: CommitID, isMerge: Bool = false, title: String, author: String,
        at: Date? = nil
    ) {
        self.id = id
        self.parent = parent
        self.isMerge = isMerge
        self.title = title
        self.author = author
        self.at = at
    }
}

// The commits that came after the one you reviewed.
package struct NewCommits: Sendable, Equatable {
    // The oldest first. Empty: there are new ones, but there are too many to list, or the commit
    // you reviewed is gone.
    package var list: [NewCommit]
    // The one you reviewed and the newest one.
    package var from: CommitID?
    package var to: CommitID?
    // The branch was force-pushed, so these took the place of what you reviewed.
    package var isReplaced: Bool

    package init(
        _ list: [NewCommit] = [], from: CommitID? = nil, to: CommitID? = nil,
        isReplaced: Bool = false
    ) {
        self.list = list
        self.from = from
        self.to = to
        self.isReplaced = isReplaced
    }

    // How many came on top. nil: that isn't known, or none did as they replaced the others.
    package var count: Int? { isReplaced || list.isEmpty ? nil : list.count }
    package var at: Date? { list.last?.at }
}

package struct Comparison: Sendable, Equatable {
    package var scope: ReviewScope
    package var bases: FullBases
    // In the order of Git, which is by path.
    package var files: [ChangedFile]
    package var says: ComparisonSays
    package var target: TargetChange
    // nil: there are none since your review, or it isn't compared with that.
    package var commits: NewCommits?
    // The files git took too long over in the whole pull request, whatever the scope. They have no
    // hunks in the list, and diff reads them.
    package let unread: Set<String>
    // The commit or tree on the left of what's shown, and each file as it differs from there.
    let from: String
    let shown: [String: ComparedFile]
    // Those, and the ones git took too long over in what's shown, such as a file's changes since
    // your review. Nobody has seen them until they're opened.
    package var notShown: Set<String> {
        unread.union(shown.filter { !$0.value.isRead }.keys)
    }

    package init(
        scope: ReviewScope, bases: FullBases, files: [ChangedFile], says: ComparisonSays,
        target: TargetChange, unread: Set<String> = []
    ) {
        self.init(
            scope: scope, bases: bases, files: files, says: says, target: target,
            from: bases.head.hex, shown: [:], unread: unread)
    }

    init(
        scope: ReviewScope, bases: FullBases, files: [ChangedFile], says: ComparisonSays,
        target: TargetChange, from: String, shown: [String: ComparedFile],
        unread: Set<String>
    ) {
        self.unread = unread
        self.scope = scope
        self.bases = bases
        self.files = files
        self.says = says
        self.target = target
        self.from = from
        self.shown = shown
    }
}
