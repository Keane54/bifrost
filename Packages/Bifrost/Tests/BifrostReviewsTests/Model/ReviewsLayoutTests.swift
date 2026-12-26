import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The folders of Reviews, made from the names of the repositories.

private let folder = URL(fileURLWithPath: "/Users/someone/.bifrost/reviews", isDirectory: true)

private func repo(_ text: String) throws -> RepoName {
    try #require(RepoName(text))
}

@Suite("reviews layout", .testTimeLimit)
struct ReviewsLayoutTests {
    @Test func theCloneIsInLowerCase() throws {
        let layout = ReviewsLayout(folder: folder)
        let name = try repo("Owner-A/Repo.B")
        expectEqual(layout.clone(name).path, "/Users/someone/.bifrost/reviews/repos/owner-a/repo.b")
        expectEqual(name.key, "owner-a/repo.b")
        expectEqual(name.description, "Owner-A/Repo.B")
    }

    @Test func theWorktreeAndTheInputFolderAreBelowTheClone() throws {
        let layout = ReviewsLayout(folder: folder)
        let name = try repo("Owner-A/Repo-A")
        let clone = layout.clone(name).path
        expectEqual(layout.worktree(name, number: 7).path, "\(clone)/.bifrost-worktrees/7")
        expectEqual(layout.inputFolder(name, number: 7).path, "\(clone)/.bifrost-io/7")
    }

    @Test func theStateFileTheCopyAndTheLockAreInTheReviewsFolder() {
        let layout = ReviewsLayout(folder: folder)
        expectEqual(layout.stateFile.path, "\(folder.path)/state.json")
        expectEqual(layout.stateCopy.path, "\(folder.path)/state.json.before-native")
        expectEqual(layout.lockFile.path, "\(folder.path)/.lock")
        expectEqual(layout.reposRoot.path, "\(folder.path)/repos")
    }
}
