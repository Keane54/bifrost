import AppKit
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Foundation
import SwiftUI
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI

// Merge in the review window (docs/behaviour/review-window.md, "Merging"): where the button is,
// what the sheet says, and what a click on it sends. MergeFlowTests has the write itself.
@MainActor
@Suite("Merge in the window", .serialized, .testTimeLimit, .tags(.window))
struct MergeModelTests {
    // MARK: - What it says

    // Only what GitHub said, and nothing can be clicked before all of it is there.
    @Test func theSheetSaysWhatGitHubSaid() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        #expect(f.point?.name == "Ready to merge" && f.point?.text == "Approved by reviewer-b")
        #expect(f.point?.button == "Merge\u{2026}" && f.point?.goal == .mergePR)
        f.note = "2 of 5 checks."
        f.github.onRead = { [weak review = f.review] _ in
            #expect(review?.merge?.canAct != true)
        }
        let model = try await f.open()
        f.github.onRead = nil
        #expect(f.review.sheet != nil && model.canAct && model.action == .merge)
        expectEqual(model.title, "Squash and merge into main?")
        #expect(model.button == "Squash and merge" && model.status == nil)
        #expect(model.note == "2 of 5 checks.")
        #expect(model.commitTitle == "One (#1)" && model.commitBody == "")
        let facts = try #require(model.facts)
        #expect(facts.branch == "topic" && facts.commits == 3 && facts.open == 2)
        #expect(facts.approvers == ["reviewer-b", "reviewer-d"] && !facts.hasMoreOpen)
        expectEqual(model.methods, [.merge, .squash])
        model.choose(.merge)
        #expect(model.title == "Merge into main?" && model.button == "Merge")
        #expect(model.commitTitle == "Merge pull request #1" && model.commitBody == "One")
        model.choose(.rebase)
        #expect(model.method == .merge && f.writes.isEmpty)
        #expect(f.review.run(.closePanel))
        #expect(f.review.sheet == nil && f.review.merge == nil && f.writes.isEmpty)
    }

    // A title GitHub didn't give is left out, and it can be merged all the same.
    @Test func aTitleNobodyKnowsIsLeftOut() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        for answer: Result<Data, GitHubError> in [
            .failure(.timedOut), .success(try FakeMerge.messages(["squashTitle": ""])),
        ] {
            f.github.answers[MergeQueries.messagesName] = answer
            let model = try await f.open()
            #expect(model.commitTitle == nil && model.commitBody == nil)
            #expect(model.canAct && model.facts != nil)
            f.review.endSheet()
        }
        // A rebase makes no commit of its own.
        let methods: [MergeMethod] = [.squash, .rebase]
        f.offer?.methods = methods
        try f.github(FakeMerge(repository: ["rebaseMergeAllowed": true]))
        let model = try await f.open()
        model.choose(.rebase)
        #expect(model.commitTitle == nil && model.commitBody == nil)
        expectEqual(model.title, "Rebase and merge into main?")
        expectEqual(model.methods, methods)
    }

    // MARK: - The commit

    // Each part goes only when you've changed it, and the other one stays GitHub's own.
    @Test func whatYouTypeIsWhatGoes() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        f.github.answers["mergePullRequest"] = .failure(.refused("No"))
        let model = try await f.open()
        func send() async -> MergeMessage? {
            await model.act(.merge, click: UserClick())
            return f.sent
        }
        #expect(await send() == MergeMessage())
        model.type(title: "Mine (#1)")
        // It was refused, so it's read again, and the words are still there.
        #expect(await send() == MergeMessage(title: "Mine (#1)"))
        #expect(model.commitTitle == "Mine (#1)" && model.canAct)
        model.type(body: "Why")
        #expect(await send() == MergeMessage(title: "Mine (#1)", body: "Why"))
        // GitHub's words again, typed or not, are left to GitHub.
        model.type(title: "One (#1)")
        model.type(body: "")
        #expect(await send() == MergeMessage())
    }

    // Esc in the text closes the sheet, and you may only want to look something up.
    @Test func whatYouTypeIsThereInTheNextSheet() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let first = try await f.open()
        first.type(title: "Mine (#1)")
        first.type(body: "Why")
        f.review.endSheet()
        let next = try await f.open()
        #expect(next !== first && next.commitTitle == "Mine (#1)" && next.commitBody == "Why")
        // A method you haven't touched has GitHub's own.
        next.choose(.merge)
        expectEqual(next.commitTitle, "Merge pull request #1")
        next.choose(.squash)
        await next.act(.merge, click: UserClick())
        #expect(f.sent == MergeMessage(title: "Mine (#1)", body: "Why"))
        #expect(f.page.mergeWords.isEmpty)
    }

    // An empty description is a choice, and an empty title isn't.
    @Test func onlyTheDescriptionCanBeEmpty() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        model.choose(.merge)
        for title in ["", "  "] {
            model.type(title: title)
            #expect(model.commitTitle == title && !model.canAct)
            await model.act(.merge, click: UserClick())
        }
        // The other method has a title.
        model.choose(.squash)
        #expect(model.canAct && f.writes.isEmpty)
        model.choose(.merge)
        model.type(title: "Mine")
        model.type(body: "")
        #expect(model.canAct && model.commitBody == "")
        await model.act(.merge, click: UserClick())
        expectEqual(f.sent, MergeMessage(title: "Mine", body: ""))
    }

    // The sheet is as high as its boxes from the first time it's measured, or the buttons would be
    // cut off, and never higher than the window it's over.
    @Test func theSheetMakesRoomForTheWords() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        func height(_ body: String) -> Double {
            model.type(body: body)
            let sheet = MergeSheet(model: model, title: "One", lastPoll: { nil }) {}
            return NSHostingView(rootView: sheet).fittingSize.height
        }
        let line = String(repeating: "word ", count: 30)
        let (short, wrapped) = (height("One"), height([line, line, line].joined(separator: "\n")))
        #expect(wrapped > short + 50)
        #expect(height(String(repeating: line, count: 100)) <= SheetLook.room.height)
    }

    // You can make the window smaller with a sheet over it.
    @Test func aSheetIsNeverWiderThanItsWindow() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        var sheets: [NSViewController] = []
        review.showSheet = { sheets.append($0) }
        review.put(
            SheetFrame(title: "One", width: SheetLook.wide) {
                Text("Two")
            } accessory: {
                EmptyView()
            } content: {
                Text("Three")
            } foot: {
                Text("Four")
            })
        let sheet = try #require(sheets.first)
        expectEqual(sheet.view.fittingSize.width, SheetLook.wide)
        review.window.setFrame(
            NSRect(origin: .zero, size: ReviewWindow.minSize), display: false)
        await waitUntil { sheet.view.fittingSize.width < SheetLook.wide }
        expectEqual(
            sheet.view.fittingSize.width, ReviewWindow.minSize.width - SheetLook.margin)
    }

    @Test func eachMethodKeepsItsOwnWords() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let methods: [MergeMethod] = [.merge, .squash, .rebase]
        f.offer?.methods = methods
        try f.github(FakeMerge(repository: ["rebaseMergeAllowed": true]))
        let model = try await f.open()
        model.type(title: "Squashed")
        model.choose(.merge)
        #expect(model.commitTitle == "Merge pull request #1" && model.commitBody == "One")
        model.type(body: "Merged")
        model.choose(.rebase)
        #expect(model.commitTitle == nil && model.commitBody == nil && model.canAct)
        // There's nothing to type in.
        model.type(title: "Rebased")
        model.choose(.squash)
        #expect(model.commitTitle == "Squashed" && model.commitBody == "")
        model.choose(.merge)
        #expect(model.commitTitle == "Merge pull request #1" && model.commitBody == "Merged")
        await model.act(.merge, click: UserClick())
        expectEqual(f.sent, MergeMessage(body: "Merged"))
    }

    // Somebody pushes and changes the title on GitHub. Your words stay, and the part you haven't
    // touched is the new one.
    @Test func aNewReadKeepsYourWords() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        model.type(body: "Mine")
        let new = try MergeFixture.commit("c")
        f.offer?.head = new
        try f.github(FakeMerge(fields: ["headRefOid": new.hex]))
        f.github.answers[MergeQueries.messagesName] = .success(
            try FakeMerge.messages([
                "mergeTitle": "Merge pull request #1", "mergeBody": "Two",
                "squashTitle": "Two (#1)", "squashBody": "* two",
            ]))
        await model.act(.merge, click: UserClick())
        #expect(f.writes.isEmpty && model.facts?.fresh.head == new && model.canAct)
        #expect(model.commitTitle == "Two (#1)" && model.commitBody == "Mine")
        model.choose(.merge)
        expectEqual(model.commitBody, "Two")
        model.choose(.squash)
        // One that can't be read takes nothing you typed with it.
        f.github.answers[MergeQueries.messagesName] = .failure(.timedOut)
        f.github.answers["mergePullRequest"] = .failure(.refused("No"))
        await model.act(.merge, click: UserClick())
        #expect(model.commitTitle == nil && model.commitBody == "Mine" && model.canAct)
        expectEqual(f.sent, MergeMessage(body: "Mine"))
    }

    // MARK: - The methods

    // Only what the row offers, the repository allows and the rules of the target leave. It starts
    // with the one GitHub would give you while that's among them.
    @Test func onlyTheMethodsYouCanUseAreThere() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let all: [MergeMethod] = [.merge, .squash, .rebase]
        f.offer?.methods = all
        func open(
            _ merge: Bool, _ squash: Bool, _ rebase: Bool, _ rulesets: [[String]] = []
        ) async throws -> MergeModel {
            f.review.endSheet()
            try f.github(
                FakeMerge(
                    repository: [
                        "mergeCommitAllowed": merge, "squashMergeAllowed": squash,
                        "rebaseMergeAllowed": rebase,
                    ], rulesets: rulesets))
            return try await f.open()
        }
        let two = try await open(true, false, true)
        #expect(two.methods == [.merge, .rebase] && two.method == .merge && two.canAct)
        let one = try await open(false, false, true)
        #expect(one.methods == [.rebase] && one.method == .rebase && one.canAct)
        expectEqual(one.button, "Rebase and merge")
        one.choose(.squash)
        expectEqual(one.method, .rebase)
        // A ruleset leaves fewer than the repository does.
        let ruled = try await open(true, true, true, [["MERGE", "REBASE"]])
        #expect(ruled.methods == [.merge, .rebase] && ruled.method == .merge && ruled.canAct)
        // None: the repository has only what the target doesn't take.
        for none in [
            try await open(false, false, false), try await open(false, true, false, [["REBASE"]]),
        ] {
            #expect(none.methods.isEmpty && none.facts == nil && none.action == .tryAgain)
            await none.act(.merge, click: UserClick())
        }
        // With a queue the method is the queue's, so there's nothing to choose either.
        f.review.endSheet()
        try f.github(FakeMerge(fields: ["isMergeQueueEnabled": true]))
        let queue = try await f.open()
        #expect(queue.methods.isEmpty && queue.action == .openOnGitHub && f.writes.isEmpty)
    }

    // MARK: - The merge

    // One click is one write, also when it's a double one. The page then says it's merged, the list
    // goes on without it, and the next one is a click or a key away, before any poll.
    @Test func aClickMergesOnce() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        model.choose(.merge)
        f.github.onWrite = { [weak github = f.github] _ in
            github?.onWrite = nil
            #expect(!model.canAct && model.isRunning)
            #expect(f.point?.text?.hasSuffix("Merging\u{2026}") == true)
            await model.act(.merge, click: UserClick())
        }
        async let one: Void = model.act(.merge, click: UserClick())
        async let two: Void = model.act(.merge, click: UserClick())
        _ = await (one, two)
        expectEqual(
            f.writes,
            [
                .mergePR(
                    pr: try #require(NodeID("PR_1")), head: try MergeFixture.commit("a"),
                    method: .merge, click: UserClick())
            ])
        #expect(f.review.sheet == nil && f.review.merge == nil)
        expectEqual(f.point?.name, "Merged")
        #expect(f.point?.text == "Into main" && f.point?.goal == .next && f.page.needs.isEmpty)
        #expect(f.page.mergeWay == nil && f.page.queue.rows.map(\.id) == [f.next])
        #expect(f.page.neighbour(1) == f.next)
        // The poll has caught up, and nothing about it changes here.
        f.workspace.source.list.queue = try MergeFixture.queue([2])
        f.workspace.head.read.state = .merged
        await f.poll()
        #expect(f.point?.name == "Merged" && f.page.pr == f.pr)
        f.page.mergePR(f.pr)
        #expect(f.writes.count == 1)
    }

    // After a merge ] goes to the one that came after it, and not back to the top of the list.
    @Test func theNextOneIsTheOneAfterIt() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        var first = try Workspace.row(3)
        first.reason = PRReason("Review requested", at: Workspace.now, step: .review)
        f.workspace.source.list.queue = PRQueue([first] + (try MergeFixture.queue([1, 2])).rows)
        let model = try await f.open()
        await model.act(.merge, click: UserClick())
        expectEqual(f.page.queue.rows.map(\.id), [first.id, f.next])
        try f.review.press("]")
        expectEqual(f.page.pr, f.next)
    }

    // GitHub refuses it. The sheet says why in GitHub's words, and only another click sends again.
    @Test func aRefusalSaysWhy() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        let said = "Base branch was modified. Review and try the merge again."
        f.github.answers["mergePullRequest"] = .failure(.refused(said))
        await model.act(.merge, click: UserClick())
        expectEqual(model.status, "GitHub refused the request: \(said)")
        #expect(f.review.sheet != nil && f.writes.count == 1 && model.canAct)
        await f.poll()
        #expect(f.writes.count == 1 && f.point?.name == "Ready to merge")
        #expect(f.point?.text?.contains(said) == true)
        // It isn't about a newer commit.
        let offer = f.offer
        f.offer?.head = try MergeFixture.commit("c")
        #expect(f.point?.text == "Approved by reviewer-b")
        f.offer = offer
        f.github.answers["mergePullRequest"] = .success(MergeFixture.took)
        await model.act(.merge, click: UserClick())
        #expect(f.writes.count == 2 && f.point?.name == "Merged")
    }

    // No answer may mean that it's merged. It's never sent again by itself, the button only looks,
    // also in a sheet that's opened again, and the next poll says how it went.
    @Test(arguments: [true, false])
    func noAnswerIsNeverSentAgain(merges: Bool) async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        await (try f.open()).act(.merge, click: UserClick())
        expectEqual(f.review.merge?.status, "Merge not confirmed.")
        #expect(f.review.merge?.facts == nil && f.review.merge?.action == .checkAgain)
        f.review.endSheet()
        #expect(f.point?.text?.hasSuffix("Merge not confirmed") == true)

        let model = try await f.open()
        #expect(model.action == .checkAgain && model.canAct)
        await model.act(.merge, click: UserClick())
        await model.act(.checkAgain, click: UserClick())
        #expect(f.writes.count == 1 && f.workspace.commands == [.refresh])
        // The look at GitHub answered, and the read of this one didn't, so nobody knows yet.
        f.github.answers[MergeQueries.freshName] = .failure(.timedOut)
        await f.poll()
        #expect(model.action == .checkAgain && f.page.mergeWay?.note == "Merge not confirmed")
        // Opening the sheet once more doesn't forget that.
        f.review.endSheet()
        let again = try await f.open()
        #expect(again.action == .checkAgain && f.page.mergeWay?.note == "Merge not confirmed")

        try f.github(FakeMerge(fields: ["state": merges ? "MERGED" : "OPEN"]))
        f.time.record(Workspace.now.addingTimeInterval(Submission.settleTime))
        await f.poll()
        expectEqual(f.writes.count, 1)
        expectEqual(f.review.sheet == nil, merges)
        expectEqual(f.point?.name, merges ? "Merged" : "Ready to merge")
        guard !merges else { return }
        let last = try #require(f.review.merge)
        #expect(last.status == "Still not merged. You can try again." && last.canAct)
        f.github.answers["mergePullRequest"] = .success(MergeFixture.took)
        await last.act(.merge, click: UserClick())
        #expect(f.writes.count == 2 && f.review.sheet == nil)
    }

    // Somebody pushes while the sheet is open. Nothing goes, whether the list knows it already or
    // only GitHub does, and the new commit takes a look and a click of its own.
    @Test(arguments: [true, false])
    func aNewerCommitSendsNothing(isInList: Bool) async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        let new = try MergeFixture.commit("c")
        try f.github(FakeMerge(fields: ["headRefOid": new.hex]))
        if isInList { f.offer?.head = new }
        await model.act(.merge, click: UserClick())
        #expect(f.writes.isEmpty)
        expectEqual(model.status, MergeTexts.notReady)
        if isInList {
            // It's what the sheet shows now.
            #expect(model.facts?.fresh.head == new && model.canAct)
        } else {
            #expect(model.facts == nil && model.action == .tryAgain)
            await model.act(.tryAgain, click: UserClick())
            #expect(model.action == .tryAgain && f.workspace.commands.last == .refresh)
            f.offer?.head = new
            await f.poll()
            #expect(model.facts?.fresh.head == new && model.status == nil)
        }
        await model.act(.merge, click: UserClick())
        guard case .mergePR(_, let head, _, _, _)? = f.writes.first else {
            Issue.record("Nothing was sent")
            return
        }
        #expect(head == new && f.writes.count == 1)
    }

    // The row went on while the sheet was open: it isn't ready, or it goes somewhere else now.
    // Nothing is even read for the write.
    @Test func whatTheRowDoesNotOfferIsNotSent() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        for change: (inout MergeOffer?) -> Void in [
            { $0 = nil }, { $0?.base = "develop" }, { $0?.methods = [.merge] },
        ] {
            let offer = f.offer
            let model = try await f.open()
            change(&f.offer)
            await model.act(.merge, click: UserClick())
            expectEqual(model.status, MergeTexts.notReady)
            f.review.endSheet()
            f.offer = offer
        }
        #expect(f.writes.isEmpty)
        #expect(!f.github.calls.contains(.read(MergeQueries.freshName)))
    }

    // It isn't ready any more when the sheet opens, so there's nothing to click but Try again.
    @Test func whatIsNotReadyHasNoButton() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        for fields: [String: Any] in [
            ["mergeStateStatus": "BLOCKED"], ["isDraft": true], ["state": "CLOSED"],
        ] {
            try f.github(FakeMerge(fields: fields))
            let model = try await f.open()
            #expect(model.status == MergeTexts.notReady && model.action == .tryAgain)
            #expect(model.facts == nil)
            await model.act(.merge, click: UserClick())
            f.review.endSheet()
        }
        f.github.answers[MergeQueries.factsName] = .failure(.timedOut)
        let model = try await f.open()
        #expect(model.action == .tryAgain && model.canAct)
        expectEqual(
            model.status, "Couldn\u{2019}t load the pull request. GitHub didn't answer in time.")
        try f.github(FakeMerge())
        await model.act(.tryAgain, click: UserClick())
        #expect(model.action == .merge && model.canAct && f.writes.isEmpty)
    }

    // The sheet is closed, or another pull request is open, while the merge goes.
    @Test func aSheetThatIsClosedEarlyStillMerges() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        f.github.onWrite = { _ in
            f.review.endSheet()
            f.review.show(f.next)
        }
        await model.act(.merge, click: UserClick())
        #expect(f.writes.count == 1 && f.page.pr == f.next)
        expectEqual(f.page.queue.rows.map(\.id), [f.next])
        #expect(f.point?.name == "Ready to merge")
    }

    // One that fails after the sheet is closed has Overview to say so, until you've been back.
    @Test func whatFailsLaterIsInOverview() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        f.github.answers["mergePullRequest"] = .failure(.refused("No"))
        f.github.onWrite = { _ in f.review.endSheet() }
        await (try f.open()).act(.merge, click: UserClick())
        #expect(f.review.sheet == nil)
        #expect(f.page.mergeWay == .here("GitHub refused the request: No"))
        let model = try await f.open()
        #expect(model.status == nil && model.canAct && f.page.mergeWay == .here(nil))
    }

    // The sheet is closed and the read before the write says no. The pull request isn't ready any
    // more by the next poll, so nothing else would say that it didn't merge.
    @Test func whatIsRefusedLaterIsInOverview() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let model = try await f.open()
        try f.github(FakeMerge(fields: ["mergeStateStatus": "BLOCKED"]))
        f.github.onRead = { _ in f.review.endSheet() }
        await model.act(.merge, click: UserClick())
        #expect(f.writes.isEmpty && f.review.sheet == nil)
        #expect(f.page.mergeWay == .here(MergeTexts.notReady))
        f.offer = nil
        f.workspace.source.list.queue = try Workspace.queue([1, 2])
        #expect(f.page.mergeWay == nil)
        #expect(f.point?.name == "Not merged" && f.point?.text == MergeTexts.notReady)
        // It's been seen once you go to another one.
        f.page.open(f.next)
        f.page.open(f.pr)
        #expect(f.point?.name != "Not merged" && f.flow.results.isEmpty)
    }

    // MARK: - Where it isn't done here

    // With a merge queue, or when nobody knows, the way is GitHub and nothing is sent, also when
    // it's switched on between the sheet and the click.
    @Test(arguments: [true, nil])
    func aMergeQueueIsForGitHub(hasQueue: Bool?) async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let queue: Any = hasQueue ?? NSNull()
        let refusal: MergeRefusal = hasQueue == true ? .queue("main") : .queueUnknown
        let model = try await f.open()
        try f.github(FakeMerge(fields: ["isMergeQueueEnabled": queue]))
        await model.act(.merge, click: UserClick())
        #expect(model.status == refusal.message && model.action == .openOnGitHub)
        #expect(f.writes.isEmpty && model.button == "Open on GitHub")
        await model.act(.openOnGitHub, click: UserClick())
        expectEqual(f.onGitHub.values, [f.pr])
        f.review.endSheet()

        // The page has read it too, so there's no Merge any more.
        f.workspace.head.hasQueue = hasQueue
        await f.poll()
        #expect(f.point?.button == "Open on GitHub" && f.point?.goal == .github)
        let words = hasQueue == true ? "main has a merge queue" : "Merge queue status unavailable"
        expectEqual(f.point?.text, "Approved by reviewer-b \u{00b7} \(words)")
        #expect(f.page.mergeWay == .onGitHub(words) && !f.page.canMerge(f.pr))
        #expect(f.writes.isEmpty)
    }

    // A build that can't merge, or a Bifrost that isn't watching GitHub.
    @Test func withoutMergeFlowTheWayIsGitHub() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let notWatching: @MainActor () -> MergeFlow? = { nil }
        for merger in [nil, notWatching] {
            f.workspace.links.merger = merger
            #expect(f.page.mergeWay == .onGitHub(nil) && f.point?.goal == .github)
            #expect(!f.page.canMerge(f.pr))
            f.page.mergePR(f.pr)
            #expect(f.review.sheet == nil && f.review.merge == nil)
        }
    }

    // MARK: - The buttons and the keys

    // The bar has it when merging is what's next, and what you've written comes first.
    @Test func theBarHasItAfterWhatYouHaveWritten() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        #expect(MergeBarButton.width(f.page) > 0 && SubmitButton.width(f.page) == 0)
        f.workspace.review.draft.summary = "Ready"
        let hasWritten = SubmitButton.words(f.page) != nil
        #expect(hasWritten && MergeBarButton.width(f.page) == 0)
        f.workspace.review = SavedReview()
        f.page.open(try Workspace.key(3))
        #expect(MergeBarButton.width(f.page) == 0)
    }

    // The row's menu opens the pull request with the sheet over it. It's only there when it can.
    @Test func theMenuOfTheRowOpensTheSheet() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        f.page.open(f.next)
        func menu(_ pr: PRKey) throws -> NSMenu {
            let row = try #require(
                f.review.listTable.rows.first { $0.id == PRListController.id(pr) })
            return try #require(row.menu?())
        }
        let item = try #require(try menu(f.pr).items.first { $0.title == "Merge\u{2026}" })
        #expect(try menu(f.next).items.allSatisfy { $0.title != "Merge\u{2026}" })
        _ = item.target?.perform(item.action)
        await f.review.mergeRead?.value
        #expect(f.page.pr == f.pr && f.review.merge?.pr == f.pr && f.writes.isEmpty)
        #expect(f.review.merge?.canAct == true)
        // Also not on one that isn't open, when its row offers no merge.
        f.review.endSheet()
        #expect(try menu(f.next).items.allSatisfy { $0.title != "Merge\u{2026}" })
    }

    // Merge… of the Reviews panel brings the window up with the same sheet, so only what the rules
    // of the branch leave is there, also when the repository allows more. Without a way to merge,
    // as in the trial build, there's only the pull request.
    @Test func theReviewsPanelOpensTheSheet() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        try f.github(FakeMerge(isLinear: true))
        f.page.open(f.next)
        f.page.section = .files
        f.review.show(f.pr, at: .merge)
        await f.review.mergeRead?.value
        #expect(f.page.pr == f.pr && f.page.section == .overview && f.review.sheet != nil)
        #expect(f.review.merge?.pr == f.pr && f.writes.isEmpty)
        #expect(f.offer?.methods == [.merge, .squash] && f.review.merge?.methods == [.squash])
        f.review.endSheet()
        f.workspace.links.merger = nil
        f.review.show(f.pr, at: .merge)
        #expect(f.page.pr == f.pr && f.review.sheet == nil)
    }

    // No key merges or even opens the sheet, and on the sheet Return and Cmd+Return do nothing.
    // Esc shows that the keys get there.
    @Test func noKeyMerges() async throws {
        let f = try await MergeFixture()
        defer { f.review.window.close() }
        let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
        for key in letters + ["Enter", "Space"] {
            for mods: Set<USKeyboard.Mod> in [[], [.shift]] {
                try f.review.press(key, mods)
                #expect(f.review.merge == nil, "\(key)")
                if f.review.sheet != nil { f.review.endSheet() }
            }
        }
        f.page.wantsTable = false
        f.page.open(f.pr)
        try f.review.press("Enter", [.meta])
        try f.review.press("Enter", [.meta, .shift])
        #expect(f.review.merge == nil)
        if f.review.sheet != nil { f.review.endSheet() }

        let model = try await f.open()
        #expect(model.canAct)
        let closed = Recorder<Bool>()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: MergeSheet(model: model, title: "One", lastPoll: { nil }) {
                closed.record(true)
            })
        defer { window.close() }
        window.layoutIfNeeded()
        func press(_ key: String, _ mods: Set<USKeyboard.Mod> = []) throws {
            let event = try #require(
                USKeyboard.keyEvent(
                    down: true, id: key, mods: mods, isRepeat: false, window: window))
            UITestApp.asKeyWindow(window) {
                if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            }
        }
        for key in letters + ["Enter", "Space"] {
            for mods: Set<USKeyboard.Mod> in [[], [.meta], [.meta, .shift]] {
                try press(key, mods)
            }
        }
        // The same in the boxes of the commit. A title has no lines, and a description does.
        func boxes(_ view: NSView) -> [WritingTextView] {
            (view as? WritingTextView).map { [$0] } ?? view.subviews.flatMap(boxes)
        }
        let content = try #require(window.contentView)
        #expect(await waitUntil { boxes(content).count == 2 })
        for (box, text) in zip(boxes(content), ["Mine", "Why"]) {
            #expect(window.makeFirstResponder(box))
            box.insertText(text, replacementRange: NSRange(0..<box.string.utf16.count))
            for mods: Set<USKeyboard.Mod> in [[], [.meta], [.meta, .shift]] {
                try press("Enter", mods)
            }
        }
        #expect(model.commitTitle == "Mine" && model.commitBody?.hasPrefix("Why\n") == true)
        boxes(content)[0].insertText("\nOne\nTwo", replacementRange: NSRange(4..<4))
        expectEqual(model.commitTitle, "MineOne Two")
        await Task.yield()
        #expect(!model.isRunning && f.writes.isEmpty && closed.values.isEmpty)
        try press("Escape")
        #expect(await waitUntil { closed.values == [true] })
        #expect(f.writes.isEmpty)
    }
}
