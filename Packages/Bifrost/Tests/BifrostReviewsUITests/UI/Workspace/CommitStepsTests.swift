// The new commits one at a time (docs/behaviour/review-window.md, "One commit at a time").
import AppKit
import BifrostFoundation
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
struct CommitStepsTests {
    private final class Reads {
        var asked: [String] = []
        var fails = false
    }

    private let reads = Reads()

    // The first pull request, reviewed before, with these commits since.
    private func made(_ titles: [String] = ["One", "Two", "Three"]) throws -> Workspace {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let commits = try Workspace.newCommits(titles)
        workspace.links.compare = { now, scope in
            var made = Workspace.comparison(now, scope, files: 3)
            if scope == .sinceReview {
                made.says = .since
                made.commits = commits
            }
            return made
        }
        workspace.links.compareCommit = { [reads] pr, commit in
            reads.asked.append(commit.title)
            if reads.fails { throw RepoError.git("No network") }
            return Workspace.comparison(try Workspace.facts(pr), files: 2)
        }
        return workspace
    }

    private func loaded(_ workspace: Workspace) async throws -> ReviewPage {
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await workspace.page.files.loading?.value
        return workspace.page
    }

    @Test func theArrowsGoOneAtATimeAndStopAtTheEnds() async throws {
        let page = try await loaded(made())
        let steps = page.steps
        #expect(steps.neighbour(-1) == nil && steps.neighbour(1)?.title == "One")
        for (at, title) in ["One", "Two", "Three"].enumerated() {
            page.show(commit: try #require(steps.neighbour(1)))
            await steps.loading?.value
            #expect(steps.open?.title == title && steps.at == at && steps.isShown)
        }
        #expect(steps.neighbour(1) == nil)
        // The last few are kept, so going back asks nothing.
        page.show(commit: try #require(steps.neighbour(-1)))
        #expect(steps.open?.title == "Two" && steps.isShown)
        expectEqual(reads.asked, ["One", "Two", "Three"])
        // Another pull request has commits of its own.
        page.open(try Workspace.key(2))
        #expect(!steps.isOpen && steps.list.isEmpty)
    }

    // What an approval, the marks and your comments are about is what you've had on the screen in
    // All, and a commit by itself never counts for that.
    @Test func aCommitLeavesTheComparisonAlone() async throws {
        let page = try await loaded(made())
        let id = page.files.comparisonID
        page.show(commit: try #require(page.steps.neighbour(1)))
        await page.steps.loading?.value
        page.steps.code.heard(.drawn(comparison: page.steps.code.comparisonID))
        #expect(page.comparisonShown == nil && page.files.viewed.isEmpty)
        #expect(page.files.comparisonID == id && page.files.isSince)
        #expect(page.isPageOpen && !page.showsFiles)
        page.closePage()
        #expect(page.showsFiles && page.files.comparisonID == id)
    }

    @Test func oneThatCantBeReadSaysWhy() async throws {
        let page = try await loaded(made())
        reads.fails = true
        page.show(commit: try #require(page.steps.neighbour(1)))
        await page.steps.loading?.value
        #expect(page.steps.problem == .some("No network") && !page.steps.isShown)
        reads.fails = false
        page.steps.load()
        await page.steps.loading?.value
        #expect(page.steps.problem == nil && page.steps.isShown)
    }

    @Test func theSizesAreReadOnce() async throws {
        let workspace = try made()
        let page = try await loaded(workspace)
        var asked: [String] = []
        workspace.links.commitSize = { _, commit in
            asked.append(commit.title)
            if commit.title == "Two" { throw Workspace.NotThere() }
            return DiffStat(files: 1, added: 2, removed: 1)
        }
        var list = page.steps.list
        // What a merge brought in is somebody else's.
        list[2].isMerge = true
        await page.steps.readSizes(list)
        await page.steps.readSizes(Array(list.prefix(1)))
        expectEqual(asked, ["One", "Two"])
        expectEqual(page.steps.sizes, [list[0].id: DiffStat(files: 1, added: 2, removed: 1)])
        // Together, as in Files.
        expectEqual(page.files.newSize?.files, 3)
        // The one that failed is read again after the next look at GitHub, and only that one.
        await workspace.poll()
        await page.steps.sizing?.value
        expectEqual(asked, ["One", "Two", "Two"])
    }

    // One page at a time is over the files.
    @Test func aCommitMakesRoomForTheOthers() async throws {
        let page = try await loaded(made())
        let commit = try #require(page.steps.neighbour(1))
        page.show(commit: commit)
        #expect(page.steps.isOpen)
        page.openMerge()
        #expect(!page.steps.isOpen)
        page.show(commit: commit)
        page.open(fix: .item(try #require(NodeID("T1"))))
        #expect(!page.steps.isOpen)
    }

    @Test func theKeysOfOneCommit() async throws {
        let workspace = try made()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let (page, steps) = (workspace.page, workspace.page.steps)
        let isListAway = review.split.listItem.isCollapsed
        #expect(!review.menuState.can(.previousCommit) && review.menuState.can(.nextCommit))
        try review.press("[", [.shift])
        #expect(!steps.isOpen)
        try review.press("]", [.shift])
        await steps.loading?.value
        #expect(steps.open?.title == "One" && review.split.listItem.isCollapsed == isListAway)
        try review.press("j")
        expectEqual(steps.code.current, "Sources/File1.swift")
        // A comment, a mark and the others belong to the whole comparison.
        for key in ["c", "n", "v", "r"] {
            steps.close()
            try review.press("]", [.shift])
            #expect(!steps.isRefused)
            try review.press(key)
            #expect(steps.isRefused && steps.isOpen, "\(key)")
        }
        #expect(page.files.viewed.isEmpty && workspace.review == SavedReview())
        #expect(!review.menuState.can(.comment))
        expectEqual(review.menuState.title(.comment), "Comment (one commit is open)")
        // The other pull requests keep their keys.
        try review.press("]")
        #expect(page.pr != (try Workspace.key(1)) && !steps.isOpen)
        try review.press("[")
        await review.openFiles(try Workspace.key(1))
        try review.press("]", [.shift])
        #expect(steps.isOpen)
        try review.press("Escape")
        #expect(!steps.isOpen && page.showsFiles)
    }
}
