import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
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
        await page.files.loading?.value
        #expect(page.files.changes == .shown)
        return page
    }

    // The target changes while the first comparison still draws, and its drawing comes late. It
    // says nothing about the one that's up.
    @Test func aLateDrawingOfTheOldComparisonDoesNotCount() async throws {
        let page = try await loaded(Workspace())
        let first = page.files.comparisonID
        let key = try Workspace.key(1)
        page.files.show(Workspace.comparison(try Workspace.facts(key, target: "release"), files: 2))
        page.files.heard(.drawn(comparison: first))
        #expect(page.comparisonShown == nil)
        page.files.heard(.drawn(comparison: page.files.comparisonID))
        #expect(page.comparisonShown?.bases.base.branch == "release")
    }

    @Test func aDrawnComparisonStopsCountingWithAnotherPR() async throws {
        let page = try await loaded(Workspace())
        page.files.heard(.drawn(comparison: page.files.comparisonID))
        #expect(page.comparisonShown != nil)
        page.open(try Workspace.key(2))
        #expect(page.comparisonShown == nil && page.files.changes == .loading)
    }

    // It folds with the reason in its header, and the whole can't be approved until it's there.
    @Test func aFileThatCannotBeLoadedFoldsAndCanBeTriedAgain() async throws {
        let workspace = try Workspace()
        let path = "Sources/File1.swift"
        workspace.unloadable = [path]
        let page = try await loaded(workspace)
        page.files.heard(.drawn(comparison: page.files.comparisonID))
        page.files.heard(.needs(path: path))
        await page.files.diffs[path]?.value
        #expect(page.files.shown[1].folded && page.files.unloaded == [path])
        #expect(page.comparisonShown == nil)
        // While it's tried again it isn't there yet, and the second try can fail too.
        page.files.loadAgain(path)
        #expect(!page.files.shown[1].folded && page.comparisonShown == nil)
        await page.files.diffs[path]?.value
        #expect(page.files.shown[1].folded && page.comparisonShown == nil)
        workspace.unloadable = []
        page.files.loadAgain(path)
        await page.files.diffs[path]?.value
        #expect(!page.files.shown[1].folded && page.files.shown[1].diff != nil)
        #expect(page.files.unloaded.isEmpty)
        #expect(page.comparisonShown != nil)
    }

    @Test func aComparisonThatComesAfterYouMovedOnIsDropped() async throws {
        let workspace = try Workspace()
        let gate = TestSignal()
        workspace.links.now = { pr, _ in
            if pr.number == 1 { _ = await gate.value(within: testWaitLimit) }
            return try Workspace.facts(pr, target: "for-\(pr.number)")
        }
        let page = workspace.page
        page.open(try Workspace.key(1))
        page.section = .files
        let late = page.files.loading
        page.open(try Workspace.key(2))
        await page.files.loading?.value
        gate.send()
        await late?.value
        #expect(page.files.comparison?.bases.base.branch == "for-2")
    }

    @Test func aFailedReadSaysSoAndCanBeTriedAgain() async throws {
        let workspace = try Workspace()
        let compare = workspace.links.compare
        workspace.links.compare = { _, _ in throw Workspace.NotThere() }
        let page = workspace.page
        page.open(try Workspace.key(1))
        page.section = .files
        await page.files.loading?.value
        #expect(page.files.changes == .failed && page.comparisonShown == nil)
        workspace.links.compare = compare
        page.files.load()
        await page.files.loading?.value
        #expect(page.files.changes == .shown)
    }

    // MARK: - What GitHub says

    // The one before stays up with its age, and with none before it nothing looks empty.
    @Test func aReadThatFailsNeverLooksLikeNone() async throws {
        let workspace = try Workspace()
        let (head, talk) = (workspace.links.head, workspace.links.talk)
        workspace.links.head = { _ in throw GitHubError.timedOut }
        workspace.links.talk = { _ in throw GitHubError.timedOut }
        let facts = workspace.page.facts
        workspace.page.open(try Workspace.key(1))
        _ = try? await facts.headRead?.value
        await facts.talkRead?.value
        #expect(facts.head == .unread(GitHubError.timedOut.message))
        #expect(facts.talk == .unread(GitHubError.timedOut.message) && !facts.isTalkOld)
        (workspace.links.head, workspace.links.talk) = (head, talk)
        workspace.talk.truncated = true
        await workspace.poll()
        #expect(facts.head == .whole(workspace.head, at: Workspace.now))
        #expect(facts.talk == .part(workspace.talk, at: Workspace.now))
        workspace.links.head = { _ in throw GitHubError.timedOut }
        await workspace.poll()
        #expect(facts.head?.value == workspace.head && facts.isHeadOld && !facts.isTalkOld)
    }

    // The mark of the tab, the requirements and the row in the list never say two things.
    @Test func checksThatCouldNotBeReadAreTheOnesOfTheList() async throws {
        let workspace = try Workspace()
        var row = try Workspace.row(1)
        row.mark = .failed
        row.others = [PRReason("2 checks failed", isBad: true, about: .checks)]
        workspace.source.list.queue = PRQueue([row])
        workspace.head.read.checks = HeadChecks()
        let page = workspace.page
        page.open(row.id)
        _ = try await page.facts.headRead?.value
        await page.facts.talkRead?.value
        #expect(page.checkMark == .failed)
        #expect(page.needs.contains { $0.state == .failed && $0.text == "2 checks failed" })
        #expect(!page.isUnread)
    }

    // Somebody may have asked for changes since the conversations were last read.
    @Test func anOldAnswerNeverSaysNobodyAskedForChanges() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        page.open(try Workspace.key(1))
        _ = try await page.facts.headRead?.value
        await page.facts.talkRead?.value
        func isSure() -> Bool {
            page.needs.contains { $0.state == .passed && $0.text == "No changes requested" }
        }
        #expect(isSure())
        workspace.links.talk = { _ in throw GitHubError.timedOut }
        await workspace.poll()
        #expect(page.facts.isTalkOld && !isSure())
    }

    // The panel lists everything the number on Submit counts.
    @Test func theDraftHasALineForAllThatGoes() throws {
        let workspace = try Workspace()
        workspace.page.open(try Workspace.key(1))
        #expect(workspace.page.draftLines.isEmpty)
        let commit = try #require(CommitID(String(repeating: "b", count: 40)))
        var draft = ReviewDraft()
        draft.summary = "Nearly there."
        draft.resolves = [
            ResolveTick(conversation: try #require(NodeID("T_1")), lastSeen: Workspace.now)
        ]
        draft.fixes = [DraftFix(id: try #require(NodeID("F_1")), commit: commit)]
        workspace.review.draft = draft
        #expect(workspace.page.draftLines.map(\.name) == ["Resolve", "Fix", "Summary"])
        #expect(QueueRow.Unsent(workspace.review)?.ready == workspace.page.draftLines.count)
    }

    @Test func itIsReadAgainOnlyAfterAnotherLookAtGitHub() async throws {
        let workspace = try Workspace()
        let facts = workspace.page.facts
        workspace.page.open(try Workspace.key(1))
        _ = try await facts.headRead?.value
        facts.follow()
        #expect(facts.headRead == nil)
        workspace.head.read.state = .merged
        await workspace.poll()
        #expect(facts.head?.value?.read.state == .merged)
        workspace.page.open(try Workspace.key(2))
        #expect(facts.head == nil && facts.talk == nil)
    }

    // MARK: - The list

    @Test func leavingIsNotedAndOpeningIsNot() throws {
        let workspace = try Workspace()
        let (one, two) = (try Workspace.key(1), try Workspace.key(2))
        workspace.page.open(one)
        workspace.page.open(one)
        workspace.page.open(two)
        workspace.page.stop()
        #expect(workspace.opened == [one, two])
    }

    @Test func theRowsStayWhereTheyAreUnderThePointer() async throws {
        let workspace = try Workspace(rows: 2)
        let page = workspace.page
        page.pointer(isOverList: true)
        workspace.source.list.queue = PRQueue([
            try Workspace.row(3), try Workspace.row(1, .reviewed), try Workspace.row(2),
        ])
        let mine = { page.queue.groups.first { $0.id == .needsAttention }?.rows.map(\.id.number) }
        #expect(mine() == [1, 2])
        page.pointer(isOverList: false)
        #expect(mine() == [2, 3])
        // One that's only parked there lets go after a while.
        page.pointer(isOverList: true)
        workspace.source.list.queue = try Workspace.queue([4])
        #expect(page.queue.rows.map(\.id.number).contains(3))
        await workspace.clock.waitForSleepers(1)
        workspace.clock.advance(by: ReviewPage.holdTime)
        await workspace.clock.waitUntilNoSleepers()
        await waitUntil { page.queue.rows.map(\.id.number) == [4] }
    }

    // The open pull request keeps its title after it has left the list, and nothing that may not be
    // true any more.
    @Test func theOpenOneStaysWhenItLeavesTheList() throws {
        let workspace = try Workspace()
        var row = try Workspace.row(2)
        row.mark = .failed
        workspace.source.list.queue = PRQueue([row])
        workspace.page.open(row.id)
        #expect(workspace.page.points.map(\.name) == ["Review requested"])
        workspace.source.list.queue = try Workspace.queue([1])
        #expect(workspace.page.row?.title == "Change 2" && workspace.page.row?.mark == nil)
        #expect(workspace.page.points.isEmpty)
    }

    // A line of the panel goes to its place in the code, and one without a place there to Overview,
    // which then has it to go to.
    @Test func aLineOfThePanelGoesToItsPlace() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        func thread(_ id: String, line: Int?, resolved: Bool = false) throws -> FullThread {
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID(id)), resolved: resolved, path: "Sources/File1.swift",
                    line: line, reviewID: nil,
                    comments: [
                        PRComment(
                            id: try #require(NodeID("C\(id)")), databaseID: 1,
                            author: Author(login: "user-b", isBot: false, association: .member),
                            body: "Why `this`?", createdAt: Workspace.now)
                    ]), isOutdated: line == nil, diffHunk: "", viewerCanReply: true, side: .right)
        }
        workspace.talk.threads = [
            try thread("T_0", line: 3, resolved: true), try thread("T_1", line: 12),
            try thread("T_2", line: nil),
        ]
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        #expect(page.talkLines.map(\.id) == ["T_1", "T_2", "T_0"])
        #expect(page.talkLines.map(\.state) == [nil, nil, "Resolved"])
        #expect(page.talkLines[0].text == "Why this?")
        page.section = .files
        await page.files.loading?.value
        page.section = .checks
        page.follow(page.talkLines[0].goal)
        #expect(page.section == .files && page.wanted == nil)
        page.follow(page.talkLines[1].goal)
        #expect(page.section == .overview)
        #expect(page.wanted == page.talkLines[1].goal)
    }

    @Test func itOpensTheOneYouLeftOrTheFirstThatNeedsYou() throws {
        let workspace = try Workspace()
        let page = workspace.page
        workspace.source.list.queue = PRQueue()
        page.openFirst()
        #expect(page.pr == nil)
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1, .waiting), try Workspace.row(2), try Workspace.row(3, .reviewed),
        ])
        page.openFirst()
        #expect(page.pr?.number == 2)
        let again = try Workspace()
        let left = try Workspace.key(3)
        again.links.lastOpened = { left }
        again.page.openFirst()
        #expect(again.page.pr == left)
        // Only when nothing's open.
        again.page.open(try Workspace.key(1))
        again.page.openFirst()
        #expect(again.page.pr?.number == 1)
    }

    // A list that GitHub gave only a part of never says there's nothing.
    @Test func aPartOfTheListIsNotAnEmptyOne() throws {
        let workspace = try Workspace()
        let rows = {
            QueueRows.make(workspace.page) { QueueRows.narrow($0, width: 356) }
                .map { "\($0.id) \($0.shows)" }
        }
        workspace.source.list.queue = PRQueue([try Workspace.row(1, .waiting)], isPart: true)
        #expect(rows().contains("nothing true"))
        workspace.source.list.queue = PRQueue([], isPart: true)
        #expect(rows().first?.contains("whole list") == true)
        workspace.source.list.queue = PRQueue()
        #expect(rows().first?.contains("none") == true)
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

    // It only takes a line of its own when what you see isn't all there is.
    @Test func theFootSaysWhatsWrongWithTheList() {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now)
        func updated() -> String? { QueueFoot.updated(list, now: Workspace.now, zone: .gmt) }
        #expect(updated() == "Updated 12:00" && QueueFoot.trouble(list) == nil)
        list.queue = PRQueue([], isPart: true)
        #expect(QueueFoot.trouble(list) == "Couldn\u{2019}t load the whole list")
        list.problem = .timedOut
        #expect(QueueFoot.trouble(list) == "Couldn\u{2019}t refresh")
        list.lastPoll = nil
        #expect(updated() == nil && QueueFoot.trouble(list) == nil)
    }

    // With nothing open there's no empty right half. Opening one, from anywhere, closes the table.
    @Test func theTableIsUpWhileNothingIsOpen() throws {
        let workspace = try Workspace()
        let page = workspace.page
        workspace.source.list.queue = PRQueue([try Workspace.row(1, .waiting)])
        page.openFirst()
        #expect(page.pr == nil && page.showsTable)
        page.open(try Workspace.key(1))
        #expect(!page.showsTable)
        page.section = .files
        page.wantsTable = true
        // Nothing in Files is in front of you then.
        #expect(page.showsTable && !page.showsFiles)
        page.open(try Workspace.key(1))
        #expect(!page.showsTable && page.showsFiles)
        // An empty list says why in the queue.
        page.wantsTable = true
        workspace.source.list.queue = PRQueue()
        #expect(!page.showsTable)
    }

    @Test func aFilterThatFindsNothingSaysHowToGoBack() throws {
        let workspace = try Workspace()
        let page = workspace.page
        page.onlyNew = true
        func first() throws -> String {
            let rows = QueueRows.make(page) { QueueRows.narrow($0, width: 356) }
            return "\(try #require(rows.first).shows)"
        }
        #expect(try first().contains("noResults"))
        page.showAll()
        #expect(try !first().contains("noResults"))
    }
}
