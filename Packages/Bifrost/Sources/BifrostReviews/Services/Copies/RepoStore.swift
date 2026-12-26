// What Bifrost has of your repositories (docs/behaviour/reviews.md, "Clones and trust"): its own
// clone of each one (RepoClones), one detached worktree and one input folder for each PR
// (WorkingCopies), all below ReviewsLayout.reposRoot, and the finished copies (SavedCopies).
// Bifrost never uses a checkout of the user.
//
// Bifrost owns these folders, but not what somebody saves in one. It puts back only the files a
// round made (WorkingCopies.putBack), never resets or cleans a worktree, and never deletes one
// itself: SavedCopies moves it out of its place, and keeps it when there's anything in it that
// isn't on GitHub. The file calls are in RepoFolders. They run on the blocking executor, because a
// slow disk can hold them.
import BifrostFoundation
import Foundation

// A failure of the repo store. message is its text for the user and the log.
package enum RepoError: Error, Sendable, Equatable {
    // A git command failed. The text says what Bifrost tried and the first line of the error
    // of git.
    case git(String)
    // A file call on the folders of the clones failed.
    case files(FileError)
    // Somebody cancelled the clone, or a stop of Reviews ended it (RepoClones.cancelClones).
    case cancelled

    package var message: String {
        switch self {
        case .git(let text): text
        case .cancelled: "Bifrost stopped the copy of the repository."
        case .files(let failure):
            "Bifrost couldn't change its copy of the repository. \(failure.message)"
        }
    }

    static let prepareFailed = "Bifrost couldn't prepare its copy of the pull request: "
}

@MainActor
package final class RepoStore {
    package let layout: ReviewsLayout
    // The git runner of the clones. The fix commit and the push of a request round use it too.
    package let git: RepoGit
    package let clones: RepoClones
    package let copies: WorkingCopies
    // The finished copies.
    package let saved: SavedCopies

    // cloneAddress gives the source of a clone: in the app, https://github.com/<owner>/<repo>.git.
    // A test gives a local bare repository. clock runs the wait after a failed clone.
    // diskChanged runs after each change of a copy's folders, so a test can stop there, and
    // diskChanging as one begins (true) and ends (false). list reads a folder, so a test can make a
    // read fail.
    package init(
        layout: ReviewsLayout, git: RepoGit, cloneAddress: @escaping @Sendable (RepoName) -> URL,
        clock: any Clock<Duration>, log: any ReviewsLog,
        diskChanged: @escaping @Sendable () -> Void = {},
        diskChanging: @escaping @Sendable (Bool) -> Void = { _ in },
        list: FolderRead? = nil
    ) {
        var git = git
        git.address = cloneAddress
        self.layout = layout
        self.git = git
        var folders = RepoFolders(
            root: layout.reposRoot.plainPath, saved: layout.savedRoot.plainPath,
            changed: diskChanged, changing: diskChanging)
        if let list { folders.list = list }
        let saved = SavedCopies(layout: layout, git: git, folders: folders)
        self.saved = saved
        clones = RepoClones(
            layout: layout, git: git, cloneAddress: cloneAddress, clock: clock, log: log,
            folders: folders, saved: saved)
        copies = WorkingCopies(layout: layout, git: git, log: log, folders: folders, saved: saved)
    }

    // Remove each clone with its worktrees and input folders (RepoClones.removeAll). The result is
    // the clones that stay. busy: the PRs whose session may still run, so their clones stay.
    package func removeAllClones(busy: Set<PRKey> = []) async throws(RepoError) -> KeptClones {
        copies.forgetHeads()
        return try await clones.removeAll(busy: busy)
    }
}
