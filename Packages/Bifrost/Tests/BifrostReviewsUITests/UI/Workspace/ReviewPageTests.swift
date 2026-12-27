import AppKit
import BifrostFoundation
import BifrostTestSupport
import BifrostWindows
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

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
        expectEqual(page.files.changes, .shown)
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
        expectEqual(page.comparisonShown?.bases.base.branch, "release")
    }

    @Test func aDrawnComparisonStopsCountingWithAnotherPR() async throws {
        let page = try await loaded(Workspace())
        page.files.heard(.drawn(comparison: page.files.comparisonID))
        #expect(page.comparisonShown != nil)
        page.open(try Workspace.key(2))
        page.section = .files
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
        page.section = .files
        await page.files.loading?.value
        gate.send()
        await late?.value
        expectEqual(page.files.comparison?.bases.base.branch, "for-2")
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
        expectEqual(page.files.changes, .shown)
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
        expectEqual(facts.head, .unread(GitHubError.timedOut.message))
        #expect(facts.talk == .unread(GitHubError.timedOut.message) && !facts.isTalkOld)
        (workspace.links.head, workspace.links.talk) = (head, talk)
        workspace.talk.truncated = true
        await workspace.poll()
        expectEqual(facts.head, .whole(workspace.head, at: Workspace.now))
        expectEqual(facts.talk, .part(workspace.talk, at: Workspace.now))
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
        expectEqual(page.checkMark, .failed)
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
        expectEqual(workspace.page.draftLines.map(\.name), ["Resolve", "Fix", "Comment"])
        expectEqual(QueueRow.Unsent(workspace.review)?.ready, workspace.page.draftLines.count)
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
        expectEqual(facts.head?.value?.read.state, .merged)
        workspace.page.open(try Workspace.key(2))
        #expect(facts.head == nil && facts.talk == nil)
    }

    // MARK: - The list

    @Test func leavingIsNotedAndOpeningIsNot() async throws {
        let workspace = try Workspace()
        let (one, two) = (try Workspace.key(1), try Workspace.key(2))
        workspace.page.isFront = true
        workspace.page.open(one)
        workspace.page.open(one)
        await workspace.page.facts.talkRead?.value
        workspace.page.open(two)
        await workspace.page.facts.talkRead?.value
        workspace.page.stop()
        expectEqual(workspace.opened, [one, two])
    }

    // It's left open while you're in another app, and what's read again there isn't seen.
    @Test func whatCameWhileYouWereAwayIsNotSeen() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        page.isFront = true
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        page.isFront = false
        workspace.source.time = Workspace.now.addingTimeInterval(600)
        await workspace.poll()
        await page.facts.talkRead?.value
        page.open(try Workspace.key(2))
        expectEqual(workspace.seen, [Workspace.now])
        // The conversations of this one never came up in front of you.
        await page.facts.talkRead?.value
        page.stop()
        expectEqual(workspace.opened.map(\.number), [1])
    }

    // It's read ahead, without a copy of its repository and without being opened.
    @Test func aRowUnderThePointerIsOnlyRead() async throws {
        let workspace = try Workspace()
        var copied: [PRKey] = []
        workspace.links.hasCopy = {
            copied.append($0)
            return true
        }
        let (page, two) = (workspace.page, try Workspace.key(2))
        page.open(try Workspace.key(1))
        _ = try await page.facts.headRead?.value
        await page.facts.talkRead?.value
        _ = await page.files.copy.copying?.result
        page.pointer(isOn: PRListController.id(two))
        await workspace.clock.waitForSleepers(1)
        workspace.clock.advance(by: PRFacts.rest)
        await waitUntil { page.facts.isKept(two) }
        #expect(page.pr?.number == 1 && workspace.opened.isEmpty)
        #expect(copied.map(\.number) == [1] && workspace.asked.isEmpty)
        page.pointer(isOn: "group:waiting")
        page.open(two)
        #expect(page.facts.head != nil && page.facts.headRead == nil)
    }

    // Every group that's open is read and compared ahead while the window is up, whatever you
    // search for. Nothing happens to the others, and none counts as opened.
    @Test func theOpenGroupsAreReadAhead() async throws {
        let workspace = try Workspace()
        var asked: [PRKey] = []
        workspace.links.hasCopy = {
            asked.append($0)
            return true
        }
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1), try Workspace.row(2, .waiting), try Workspace.row(3, .drafts),
            try Workspace.row(4, .waiting), try Workspace.row(5, .closed),
        ])
        let (page, facts) = (workspace.page, workspace.page.facts)
        page.fold(.drafts)
        page.search = "Change 1"
        page.open(try Workspace.key(1))
        page.start()
        let (two, three, four) = (
            try Workspace.key(2), try Workspace.key(3), try Workspace.key(4)
        )
        await waitUntil { [two, three, four].allSatisfy(facts.isKept) }
        await waitUntil { workspace.links.kept.comparedCount == 3 }
        #expect(!facts.isKept(try Workspace.key(5)) && workspace.opened.isEmpty)
        #expect(!asked.contains { $0.number == 5 })
        page.stop()
        #expect(workspace.links.kept[four] != nil)
    }

    // Drawing the list reads it many times over. It's only worked out again for a change, and then
    // once.
    @Test func theListIsWorkedOutOnceForEachChange() throws {
        let workspace = try Workspace()
        workspace.source.list.queue = try PictureQueue.make()
        let page = workspace.page
        let list = PRListController(page: page, bar: ReviewBarState())
        list.view.frame = NSRect(x: 0, y: 0, width: 300, height: 900)
        list.view.layoutSubtreeIfNeeded()
        // How often it's worked out for a change, and the rows it has then.
        func draw(after change: () -> Void) -> (times: Int, rows: [PRQueueRow]) {
            let count = page.keptQueue.count
            change()
            _ = page.listSeen
            list.refresh()
            return (page.keptQueue.count - count, page.queue.rows)
        }
        let all = page.queue.rows
        #expect(draw {} == (0, all))
        let one = try #require(all.first { !$0.isNew })
        #expect(draw { page.search = one.id.text } == (1, [one]))
        #expect(draw { page.showAll() } == (1, all))
        let new = all.filter(\.isNew)
        #expect(draw { page.onlyNew = true } == (1, new))
        // The open one stays whatever the filter says.
        #expect(draw { page.open(one.id) }.rows.count == new.count + 1)
        #expect(draw { page.showAll() } == (1, all))
        #expect(draw { page.repo = one.id.repo }.rows == all.filter { $0.id.repo == one.id.repo })
        #expect(draw { page.showAll() } == (1, all))
        #expect(draw { workspace.source.list.queue = PRQueue([one]) } == (1, [one]))
        // Under the pointer the rows stay.
        #expect(draw { page.pointer(isOverList: true) } == (1, [one]))
        #expect(draw { workspace.source.list.queue = PRQueue(all) } == (1, [one]))
        #expect(draw { page.pointer(isOverList: false) } == (1, all))
    }

    @Test func theRowsStayWhereTheyAreUnderThePointer() async throws {
        let workspace = try Workspace(rows: 2)
        let page = workspace.page
        page.pointer(isOverList: true)
        workspace.source.list.queue = PRQueue([
            try Workspace.row(3), try Workspace.row(1, .reviewed), try Workspace.row(2),
        ])
        let mine = { page.queue.groups.first { $0.id == .needsAttention }?.rows.map(\.id.number) }
        expectEqual(mine(), [1, 2])
        page.pointer(isOverList: false)
        expectEqual(mine(), [2, 3])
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
        workspace.source.list.queue = try Workspace.queue([1])
        #expect(workspace.page.row?.title == "Change 2" && workspace.page.row?.mark == nil)
    }

    // Down to the panel's narrowest there's room for the whole name of each tab, with its number.
    @Test func theTabsOfThePanelAreNeverCutOff() {
        func width(_ counts: [Int]) -> CGFloat {
            NSHostingView(
                rootView: PanelTabs(
                    picked: .conversations, counts: Array(zip(PanelTab.allCases, counts)),
                    pick: { _ in })
            ).fittingSize.width
        }
        #expect(width([0, 0, 0]) > 200)
        let full = width([88, 88, 88])
        #expect(full <= PanelTabs.least)
        expectEqual(width([1000, 88, 88]), width([100, 88, 88]))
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
        expectEqual(page.talkLines.map(\.id), ["T_1", "T_2", "T_0"])
        expectEqual(page.talkLines.map(\.state), [nil, nil, "Resolved"])
        expectEqual(page.talkLines[0].text, "Why this?")
        page.section = .files
        await page.files.loading?.value
        page.section = .checks
        page.follow(page.talkLines[0].goal)
        #expect(page.section == .files && page.wanted == nil)
        page.follow(page.talkLines[1].goal)
        expectEqual(page.section, .feedback)
        expectEqual(page.wanted, page.talkLines[1].goal)
    }

    // Overview names what the row's reason is about: the text of a review, and the conversation
    // somebody waits in although a bot said something after them.
    @Test func overviewHasWhatWaitsForAnAnswer() async throws {
        let workspace = try Workspace()
        func comment(_ id: String, _ author: String, isBot: Bool = false) throws -> PRComment {
            PRComment(
                id: try #require(NodeID(id)), databaseID: 1,
                author: Author(login: author, isBot: isBot, association: .member),
                body: "From \(author).", createdAt: Workspace.now)
        }
        workspace.source.list.account = "user-a"
        var row = try Workspace.row(1)
        row.isYours = true
        row.reason = PRReason("user-b commented", step: .reply, about: .words)
        workspace.source.list.queue = PRQueue([row])
        workspace.talk.threads = [
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID("T_1")), resolved: false,
                    path: "Sources/File1.swift", line: 3,
                    comments: [
                        try comment("C_1", "user-b"), try comment("C_2", "helper", isBot: true),
                    ]), isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right)
        ]
        workspace.talk.reviews = [
            PRReview(
                id: try #require(NodeID("R_1")), databaseID: 1,
                author: Author(login: "user-c", isBot: false, association: .member),
                state: .commented, body: "Why now?", submittedAt: Workspace.now,
                commit: String(repeating: "a", count: 40))
        ]
        workspace.page.open(try Workspace.key(1))
        await workspace.page.facts.talkRead?.value
        expectEqual(Set(workspace.page.waitingReplies.map(\.author)), ["user-b", "user-c"])
        // In somebody else's only a conversation you're in waits for you.
        row.isYours = false
        workspace.source.list.queue = PRQueue([row])
        expectEqual(workspace.page.waitingReplies.map(\.author), [])
        workspace.talk.threads[0].thread.comments.insert(try comment("C_0", "user-a"), at: 0)
        await workspace.poll()
        expectEqual(workspace.page.waitingReplies.map(\.author), ["user-b"])
        #expect(workspace.page.waitingReplies[0].isAnswer)
        // And not once you've answered, whatever a bot has said after it.
        workspace.talk.threads[0].thread.comments.insert(try comment("C_3", "user-a"), at: 2)
        await workspace.poll()
        expectEqual(workspace.page.waitingReplies.map(\.author), [])
    }

    // A list you've opened in Overview is still open when you come back to it, and another pull
    // request starts with everything folded.
    @Test func whatYouOpenInOverviewStaysOpen() throws {
        let page = try Workspace().page
        page.open(try Workspace.key(1))
        func isOpen(_ part: TalkFold) -> Bool {
            !page.talkFolds.isFolded(part, usually: true)
        }
        #expect(!isOpen(.said) && !isOpen(.commits))
        page.fold(.said)
        page.section = .files
        page.section = .overview
        page.talkFolds.start(page.pr)
        #expect(isOpen(.said) && !isOpen(.commits))
        page.fold(.said)
        #expect(!isOpen(.said))
        page.fold(.said)
        page.open(try Workspace.key(2))
        page.talkFolds.start(page.pr)
        #expect(!isOpen(.said))
    }

    // The resolved ones wait until you ask for them, or a line leads to one. J and K go through
    // what you see.
    @Test func theConversationsStepAndUnfold() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        func thread(_ id: String, _ review: String?, at: Double, isResolved: Bool) throws
            -> FullThread
        {
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID(id)), resolved: isResolved,
                    path: "Sources/File1.swift", line: nil,
                    reviewID: review.flatMap(NodeID.init),
                    comments: [
                        PRComment(
                            id: try #require(NodeID("C\(id)")), databaseID: 1,
                            author: Author(login: "user-b", isBot: false, association: .member),
                            body: "Why?", createdAt: Workspace.now.addingTimeInterval(at))
                    ]), isOutdated: true, diffHunk: "", viewerCanReply: true)
        }
        workspace.talk.reviews = [
            PRReview(
                id: try #require(NodeID("R1")), databaseID: 1,
                author: Author(login: "user-b", isBot: false, association: .member),
                state: .commented, body: "", submittedAt: Workspace.now.addingTimeInterval(10))
        ]
        workspace.talk.threads = [
            try thread("T1", "R1", at: 1, isResolved: false),
            try thread("T2", "R1", at: 2, isResolved: true),
            try thread("T3", "R1", at: 3, isResolved: false),
            try thread("T4", nil, at: 20, isResolved: false),
        ]
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        page.talkFolds.start(page.pr)
        #expect(!page.stepsTalks)
        page.section = .feedback
        #expect(page.stepsTalks && page.talkOrder.map(\.text) == ["T4", "T1", "T3"])
        var steps: [String?] = []
        for step in [1, 1, 1, 1, -1] {
            page.stepTalk(step)
            steps.append(page.talkFolds.current?.text)
        }
        expectEqual(steps, ["T4", "T1", "T3", "T3", "T1"])
        page.reveal("T2")
        expectEqual(page.talkOrder.map(\.text), ["T4", "T1", "T3", "T2"])
        // What leads to one opens it, and so did J and K.
        let agents = page.agentCards
        let items = page.talkItems(page.talkCards, agents)
        expectEqual(items.map(\.id), ["T4", "T1", "T3", "T2"])
        #expect(items.allSatisfy { !page.isFolded($0, agents) })
        // One that isn't on the screen any more isn't where the next step starts.
        page.stepTalk(2)
        expectEqual(page.talkFolds.current?.text, "T2")
        page.talkFolds.showsAll = false
        page.stepTalk(1)
        expectEqual(page.talkFolds.current?.text, "T4")
        page.talkFolds.start(try Workspace.key(2))
        #expect(!page.talkFolds.showsAll && page.talkFolds.current == nil)
        page.section = .checks
        #expect(!page.stepsTalks)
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
        expectEqual(page.pr?.number, 2)
        let again = try Workspace()
        let left = try Workspace.key(3)
        again.links.lastOpened = { left }
        again.page.openFirst()
        expectEqual(again.page.pr, left)
        // Only when nothing's open.
        again.page.open(try Workspace.key(1))
        again.page.openFirst()
        expectEqual(again.page.pr?.number, 1)
    }

    // A list that GitHub gave only a part of never says there's nothing.
    @Test func aPartOfTheListIsNotAnEmptyOne() throws {
        let workspace = try Workspace()
        let rows = {
            QueueRows.make(workspace.page) { QueueRows.narrow($0, width: 320) }
                .map { "\($0.id) \($0.shows)" }
        }
        workspace.source.list.queue = PRQueue([try Workspace.row(1, .waiting)], isPart: true)
        #expect(rows().contains("nothing true"))
        workspace.source.list.queue = PRQueue([], isPart: true)
        expectEqual(rows().first?.contains("whole list"), true)
        workspace.source.list.queue = PRQueue()
        expectEqual(rows().first?.contains("none"), true)
    }

    @Test func foldedGroupsAreSkippedAndASearchOpensThem() throws {
        let workspace = try Workspace()
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1), try Workspace.row(2, .waiting), try Workspace.row(3, .closed),
        ])
        let page = workspace.page
        expectEqual(page.neighbour(1)?.number, 1)
        page.open(try Workspace.key(2))
        #expect(page.neighbour(1) == nil && page.neighbour(-1)?.number == 1)
        #expect(page.isFolded(.closed) && !page.isFolded(.waiting))
        page.fold(.closed)
        expectEqual(page.neighbour(1)?.number, 3)
        page.fold(.closed)
        page.search = "Change 3"
        #expect(!page.isFolded(.closed) && page.neighbour(1)?.number == 3)
    }

    @Test func theClockOnlyRunsWhileTheWindowIsOpen() async throws {
        let workspace = try Workspace()
        expectEqual(workspace.clock.sleeperCount, 0)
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
        expectEqual(page.codeSize, 24)
        for _ in 0..<40 { page.zoom(.zoomOut) }
        expectEqual(page.codeSize, 9)
        page.zoom(.reset)
        expectEqual(page.codeSize, 12)
    }

    // It only takes a line of its own when what you see isn't all there is.
    @Test func theFootSaysWhatsWrongWithTheList() {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now)
        func updated() -> String? { QueueFoot.updated(list, now: Workspace.now, zone: .gmt) }
        func trouble() -> String? { QueueFoot.trouble(list, now: Workspace.now, zone: .gmt) }
        #expect(updated() == "Updated 12:00" && trouble() == nil)
        list.queue = PRQueue([], isPart: true)
        expectEqual(trouble(), "Couldn\u{2019}t load the whole list")
        // With the time of the list you still see.
        list.problem = .timedOut
        expectEqual(trouble(), "Couldn\u{2019}t refresh, 12:00")
        list.lastPoll = nil
        #expect(updated() == nil && trouble() == nil)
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
            let rows = QueueRows.make(page) { QueueRows.narrow($0, width: 320) }
            return "\(try #require(rows.first).shows)"
        }
        #expect(try first().contains("noResults"))
        page.showAll()
        #expect(try !first().contains("noResults"))
    }
}
