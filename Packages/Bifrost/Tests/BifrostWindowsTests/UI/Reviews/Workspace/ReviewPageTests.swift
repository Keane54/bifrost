import BifrostReviews
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// The page of the review window without a window: what a late answer, a new comparison and a file
// that can't be loaded do, and how the list behaves.
@Suite("review page", .testTimeLimit)
@MainActor
struct ReviewPageTests {
    private func loaded(_ workspace: Workspace) async throws -> ReviewPage {
        let page = workspace.page
        page.open(try Workspace.key(1))
        page.section = .files
        await page.loading?.value
        #expect(page.changes == .shown)
        return page
    }

    // The target changes while the first comparison still draws, and its drawing comes late. It
    // says nothing about the one that's up.
    @Test func aLateDrawingOfTheOldComparisonDoesNotCount() async throws {
        let page = try await loaded(Workspace())
        let first = page.comparisonID
        let key = try Workspace.key(1)
        page.show(Workspace.comparison(try Workspace.facts(key, target: "release"), files: 2))
        page.heard(.drawn(comparison: first))
        #expect(page.comparisonShown == nil)
        page.heard(.drawn(comparison: page.comparisonID))
        #expect(page.comparisonShown?.bases.base.branch == "release")
    }

    @Test func aDrawnComparisonStopsCountingWithAnotherPR() async throws {
        let page = try await loaded(Workspace())
        page.heard(.drawn(comparison: page.comparisonID))
        #expect(page.comparisonShown != nil)
        page.open(try Workspace.key(2))
        #expect(page.comparisonShown == nil && page.changes == .loading)
    }

    // It folds with the reason in its header, and the whole can't be approved until it's there.
    @Test func aFileThatCannotBeLoadedFoldsAndCanBeTriedAgain() async throws {
        let workspace = try Workspace()
        let path = "Sources/File1.swift"
        workspace.unloadable = [path]
        let page = try await loaded(workspace)
        page.heard(.drawn(comparison: page.comparisonID))
        page.heard(.needs(path: path))
        await page.diffs[path]?.value
        #expect(page.files[1].folded && page.unloaded == [path])
        #expect(page.comparisonShown == nil)
        workspace.unloadable = []
        page.loadAgain(path)
        await page.diffs[path]?.value
        #expect(!page.files[1].folded && page.files[1].diff != nil && page.unloaded.isEmpty)
        #expect(page.comparisonShown != nil)
    }

    @Test func aComparisonThatComesAfterYouMovedOnIsDropped() async throws {
        let workspace = try Workspace()
        let gate = TestSignal()
        workspace.links.now = { pr in
            if pr.number == 1 { _ = await gate.value(within: testWaitLimit) }
            return try Workspace.facts(pr, target: "for-\(pr.number)")
        }
        let page = workspace.page
        page.open(try Workspace.key(1))
        page.section = .files
        let late = page.loading
        page.open(try Workspace.key(2))
        await page.loading?.value
        gate.send()
        await late?.value
        #expect(page.comparison?.bases.base.branch == "for-2")
    }

    @Test func aFailedReadSaysSoAndCanBeTriedAgain() async throws {
        let workspace = try Workspace()
        let compare = workspace.links.compare
        workspace.links.compare = { _, _ in throw Workspace.NotThere() }
        let page = workspace.page
        page.open(try Workspace.key(1))
        page.section = .files
        await page.loading?.value
        #expect(page.changes == .failed && page.comparisonShown == nil)
        workspace.links.compare = compare
        page.load()
        await page.loading?.value
        #expect(page.changes == .shown)
    }

    // MARK: - The list

    @Test func openingAndLeavingAreNoted() throws {
        let workspace = try Workspace()
        let (one, two) = (try Workspace.key(1), try Workspace.key(2))
        workspace.page.open(one)
        workspace.page.open(one)
        workspace.page.open(two)
        workspace.page.stop()
        #expect(workspace.opened == [one, one, two, two])
    }

    @Test func theRowsStayWhereTheyAreUnderThePointer() throws {
        let workspace = try Workspace(rows: 2)
        workspace.page.pointer(isOverList: true)
        workspace.source.list.queue = PRQueue([
            try Workspace.row(3), try Workspace.row(1, .reviewed), try Workspace.row(2),
        ])
        #expect(workspace.page.queue.groups[0].rows.map(\.id.number) == [1, 2, 3])
        workspace.page.pointer(isOverList: false)
        #expect(workspace.page.queue.groups[0].rows.map(\.id.number) == [3, 2])
    }

    // The open pull request keeps its words after it has left the list.
    @Test func theOpenOneStaysWhenItLeavesTheList() throws {
        let workspace = try Workspace()
        workspace.page.open(try Workspace.key(2))
        workspace.source.list.queue = try Workspace.queue([1])
        #expect(workspace.page.row?.title == "Change 2")
    }

    @Test func foldedGroupsAreSkippedAndASearchOpensThem() throws {
        let workspace = try Workspace()
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1), try Workspace.row(2, .waiting), try Workspace.row(3, .closed),
        ])
        let page = workspace.page
        #expect(page.neighbour(1)?.number == 1)
        page.open(try Workspace.key(2))
        #expect(page.neighbour(1) == nil && page.neighbour(-1)?.number == 1)
        #expect(page.isFolded(.closed) && !page.isFolded(.waiting))
        page.fold(.closed)
        #expect(page.neighbour(1)?.number == 3)
        page.fold(.closed)
        page.search = "Change 3"
        #expect(!page.isFolded(.closed) && page.neighbour(1)?.number == 3)
    }

    @Test func theClockOnlyRunsWhileTheWindowIsOpen() async throws {
        let workspace = try Workspace()
        #expect(workspace.clock.sleeperCount == 0)
        workspace.page.start()
        await workspace.clock.waitForSleepers(1)
        workspace.clock.advance(by: ReviewPage.tick)
        await workspace.clock.waitForSleepers(1)
        workspace.page.stop()
        await workspace.clock.waitUntilNoSleepers()
    }

    @Test func theCodeSizeHasLimits() throws {
        let page = try Workspace().page
        for _ in 0..<40 { page.zoom(.zoomIn) }
        #expect(page.codeSize == 24)
        for _ in 0..<40 { page.zoom(.zoomOut) }
        #expect(page.codeSize == 9)
        page.zoom(.reset)
        #expect(page.codeSize == 12)
    }

    @Test func theFootSaysWhenItLooked() {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now)
        #expect(PRListFoot.text(list, now: Workspace.now, zone: .gmt) == "Updated 12:00")
        list.problem = .timedOut
        #expect(
            PRListFoot.text(list, now: Workspace.now, zone: .gmt)
                == "Couldn\u{2019}t refresh. Showing 12:00.")
        list.lastPoll = nil
        #expect(PRListFoot.text(list, now: Workspace.now, zone: .gmt) == nil)
    }
}
