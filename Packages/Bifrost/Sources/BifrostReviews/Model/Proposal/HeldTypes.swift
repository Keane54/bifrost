// The values around held changes in the clone (HeldChanges): what a round asks Bifrost to hold,
// why it couldn't, what a rebuild on a new head gives, and the patch as the card reads it.
import Foundation

// One change a round keeps back for the user: the item it's for, the commit message, and the
// paths of the worktree that go in the commit.
package struct HeldPlan: Sendable, Equatable {
    package var owner: NodeID
    package var message: String
    package var paths: [String]

    package init(owner: NodeID, message: String, paths: [String]) {
        self.owner = owner
        self.message = message
        self.paths = paths
    }
}

// Why Bifrost couldn't hold a change or rebuild one.
package enum HeldFailure: Error, Sendable, Equatable {
    // A path, or the commit git made, breaks the held rule of a commit (CommitFileRule,
    // FixCommit.checkMade).
    case refused(CommitFileRefusal)
    // A git command failed. The text is for the log.
    case git(String)

    // The same failure from the check of a made commit, which never gives uncommitFailed.
    init(_ failure: FixCommitFailure) {
        switch failure {
        case .refused(let refusal): self = .refused(refusal)
        case .git(let reason): self = .git(reason)
        case .uncommitFailed: self = .git("git couldn't move a commit back to changes.")
        }
    }
}

// A held change made again on a new head: the patch the user saw, byte for byte, now on that
// head and kept under its own ref, or out of date.
package enum Rebuilt: Sendable, Equatable {
    case same(HeldChange)
    case outOfDate
}

// The patch of a held change, as the card reads it.
package enum PatchRead: Sendable, Equatable {
    // The diff as git wrote it, whatever its size up to what git hands over.
    case text(String)
    // More than git hands over at all (RepoGit.outputLimit).
    case overflow
    // The commit isn't in the clone any more.
    case missing
    // git couldn't hand it over just now, though the commit may well be there.
    case unread
}

// Whether the clone still has a held commit (HeldChanges.find).
package enum HeldFind: Sendable, Equatable {
    case here, gone
    // git couldn't answer, so it's neither.
    case unread
}
