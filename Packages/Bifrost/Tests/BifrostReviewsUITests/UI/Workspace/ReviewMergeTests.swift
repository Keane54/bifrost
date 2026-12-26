import AppKit
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The page of a resolved merge (docs/behaviour/review-window.md, "A resolved merge"). How it's
// made, kept and pushed is in ConflictRoundJourneyTests, with a real repository.
@Suite("a resolved merge in a review", .testTimeLimit)
@MainActor
final class ReviewMergeTests {
    private let workspace: Workspace
    private let pr: PRKey
    private var waiting: WaitingMerge?
    private var fails = false
    private var merge: ReviewMerge { workspace.page.merge }

    init() throws {
        workspace = try Workspace()
        pr = try Workspace.key(1)
        waiting = WaitingMerge(
            commit: try Self.commit("1"), head: try Self.commit("a"), base: try Self.commit("b"),
            branch: "topic", target: "main", files: ["Sources/File0.swift"])
        workspace.links.merge = { [weak self] pr in pr == self?.pr ? self?.waiting : nil }
        workspace.links.mergeShown = { [weak self] pr, _ in
            guard let self, !fails else { throw Workspace.NotThere() }
            return MergeShown(
                comparison: Workspace.comparison(try Workspace.facts(pr), files: 1), others: 2,
                oneSided: [OneSided(path: "Sources/File0.swift", target: "main")])
        }
    }

    private static func commit(_ letter: String) throws -> CommitID {
        try #require(CommitID(String(repeating: letter, count: 40)))
    }

    private func openPage() async throws {
        workspace.page.open(pr)
        _ = try await workspace.page.facts.headRead?.value
        merge.openPage()
        await merge.loading?.value
    }

    // While the sending is switched off it can be read and discarded, and nothing goes.
    @Test func itIsReadAndDiscardedButNotPushed() async throws {
        try await openPage()
        #expect(merge.isOpen && merge.problem == nil && !workspace.page.showsFiles)
        expectEqual(merge.code.shown.map(\.path), ["Sources/File0.swift"])
        let (open, shown) = (try #require(merge.open), try #require(merge.shown))
        expectEqual(
            MergeText.files(open, shown),
            "1 file had conflicts. 2 other files came in without any and "
                + "aren\u{2019}t shown.")
        #expect(!merge.canPush)
        merge.push(click: UserClick())
        // Nothing would happen while the agent works on the pull request, so it's off then.
        workspace.links.isBusy = { [pr] in $0 == pr }
        #expect(!merge.canDiscard)
        merge.discard()
        #expect(workspace.commands.isEmpty && merge.isOpen)
        workspace.links.isBusy = { _ in false }
        #expect(merge.canDiscard)
        merge.discard()
        // It stays while the merge does.
        #expect(workspace.commands == [.discardMerge(pr, open.commit)] && merge.isOpen)
        waiting = nil
        #expect(!merge.isOpen && merge.problem == nil)
        // The next one has a page of its own.
        waiting = WaitingMerge(
            commit: try Self.commit("2"), head: open.head, base: open.base, branch: open.branch,
            target: open.target, files: open.files)
        #expect(!merge.isOpen)
        merge.openPage()
        #expect(merge.isOpen && merge.shown == nil)
        workspace.page.stop()
    }

    // Once it's on, only the merge on the page goes, and only while all of it can be read and
    // GitHub has no newer commit.
    @Test func onlyWhatYouReadCanBePushed() async throws {
        workspace.links.sendsFixes = true
        workspace.unloadable = ["Sources/File0.swift"]
        try await openPage()
        #expect(merge.canPush)
        merge.code.heard(.needs(path: "Sources/File0.swift"))
        await merge.code.diffs["Sources/File0.swift"]?.value
        #expect(!merge.canPush)
        workspace.unloadable = []
        merge.code.fold("Sources/File0.swift")
        await merge.code.diffs["Sources/File0.swift"]?.value
        #expect(merge.canPush)

        workspace.head.read.head = try Self.commit("c")
        await workspace.poll()
        #expect(merge.problem == .newCommit(try Self.commit("c")) && !merge.canPush)
        workspace.head.read.head = try Self.commit("a")
        await workspace.poll()
        #expect(merge.canPush)

        // Another merge took its place. The page never turns into that one.
        let first = try #require(waiting)
        waiting?.commit = try Self.commit("2")
        #expect(merge.problem == .gone && !merge.canPush && merge.open == nil)
        waiting = first
        merge.push(click: UserClick())
        #expect(
            workspace.commands == [.pushMerge(pr, first.commit, click: UserClick())]
                && !merge.isOpen)
        workspace.page.stop()
    }

    // The branch moves, or the merge goes, while the sheet asks. A yes that comes then sends
    // nothing, and the page stays to say why.
    @Test func aLateYesDoesntPushAMergeThatIsOutOfDate() async throws {
        workspace.links.sendsFixes = true
        try await openPage()
        #expect(merge.canPush)

        let new = try Self.commit("c")
        workspace.head.read.head = new
        await workspace.poll()
        merge.push(click: UserClick())
        #expect(workspace.commands.isEmpty && merge.isOpen && merge.problem == .newCommit(new))
        workspace.head.read.head = try Self.commit("a")
        await workspace.poll()
        #expect(merge.canPush)

        waiting?.commit = try Self.commit("2")
        merge.push(click: UserClick())
        #expect(workspace.commands.isEmpty && merge.isOpen && merge.problem == .gone)
        waiting = nil
        merge.push(click: UserClick())
        #expect(workspace.commands.isEmpty && merge.isOpen && merge.problem == .gone)
        workspace.page.stop()
    }

    @Test func aMergeThatCantBeReadIsTriedAgain() async throws {
        workspace.links.sendsFixes = true
        fails = true
        try await openPage()
        guard case .notRead? = merge.problem else {
            Issue.record("The page doesn't say that it couldn't load.")
            return
        }
        #expect(!merge.canPush)
        fails = false
        merge.tryAgain()
        await merge.loading?.value
        #expect(merge.problem == nil && merge.canPush)
        workspace.page.stop()
    }

    // It covers the view you came from, and Esc brings you back. The question about pushing merges
    // by itself is only there while it's asked.
    @Test func thePageAsksAndEscLeavesIt() async throws {
        try await openPage()
        #expect(!merge.asksAboutPushes)
        workspace.links.asksAboutPushes = { true }
        #expect(merge.asksAboutPushes)
        merge.answerPushes(false)
        expectEqual(workspace.commands, [.answerPushes(false)])
        let review = workspace.window()
        defer { review.window.close() }
        await review.settle { review.split.content.showsPage }
        try review.press("Escape")
        #expect(!merge.isOpen)
        merge.openPage()
        workspace.page.open(try Workspace.key(2))
        #expect(!merge.isOpen && merge.waiting == nil)
        workspace.page.stop()
    }
}
