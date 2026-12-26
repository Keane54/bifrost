import AppKit
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import BifrostWindows
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Update branch in the review window (docs/behaviour/review-window.md, "Updating the branch"): when
// it's there, what its sheet says, and what a click on it sends. BranchFlowTests has the write.
@MainActor
@Suite("Update branch in the window", .serialized, .testTimeLimit, .tags(.window))
struct UpdateModelTests {
    private let github = FakeGitHub()
    private let merger: MergeFlow
    private let time = Recorder<Date>()
    private let pr: PRKey

    init() throws {
        pr = try Workspace.key(1)
        merger = MergeFlow(github: GitHubClient(access: github))
        try show(FakeBranch())
        github.answers[BranchQueries.incomingName] = .success(
            try FakeBranch.incoming(3, ["Older", "Newer"]))
    }

    private func flow(sends: Bool = true) -> BranchFlow {
        BranchFlow(
            sends: sends, github: GitHubClient(access: github), merger: merger, turns: PRTurns(),
            busy: { _ in false }, now: { [time] in time.values.last ?? Workspace.now })
    }

    private func show(_ branch: FakeBranch) throws {
        github.answers[BranchQueries.nowName] = .success(try branch.answer())
    }

    // GitHub's answer to the write, with what the branch is after it.
    private func answer(_ answer: Result<Data, GitHubError>, then branch: FakeBranch) throws {
        let after = try branch.answer()
        github.answers["updatePullRequestBranch"] = answer
        github.onWrite = { [github] _ in github.answers[BranchQueries.nowName] = .success(after) }
    }

    private let took = Result<Data, GitHubError>.success(
        Data(#"{"data":{"updatePullRequestBranch":{"pullRequest":{"id":"PR_1"}}}}"#.utf8))

    // The head of each update that was sent.
    private var sent: [CommitID] {
        github.calls.compactMap {
            if case .write(.updateBranch(_, let head, _)) = $0 { head } else { nil }
        }
    }

    // MARK: - The sheet

    // Everything it does is there before the button can be clicked, and one click is one write.
    @Test func itSaysWhatHappensBeforeItDoes() async throws {
        let model = UpdateModel(pr: pr, flow: flow())
        #expect(model.action == .update && !model.canAct)
        // Not while the list is still on its way either.
        github.onRead = { name in
            if name == BranchQueries.incomingName {
                #expect(!model.canAct && model.incomingTitle == "Loading commits\u{2026}")
            }
        }
        await model.open()
        github.onRead = nil
        expectEqual(
            model.effects,
            [
                "Merges the latest main into this branch with a merge commit",
                "May dismiss approvals: reviewer-b", "Checks may run again",
            ])
        #expect(model.incomingTitle == "3 commits from main" && model.more == 1)
        expectEqual(model.commits.map(\.headline), ["Newer", "Older"])
        #expect(model.canAct && model.status == nil && model.reason == nil && sent.isEmpty)

        try answer(took, then: FakeBranch().updated)
        await model.act(.update, click: UserClick())
        expectEqual(sent.map(\.hex), [FakeBranch.hex("a")])
        #expect(model.status == "Updated with main." && model.action == nil && !model.canAct)
        #expect(model.effects.isEmpty && model.incomingTitle == nil && model.reason == nil)
        expectEqual(
            model.comparison?.absoluteString,
            "https://github.com/Owner/repo/compare/\(FakeBranch.hex("a"))..."
                + FakeBranch.hex("e"))
    }

    // The sheet can only say "may" beforehand. Afterwards it says what GitHub shows, also when an
    // approval goes a moment later.
    @Test func afterwardsItSaysWhetherTheApprovalsAreStillThere() async throws {
        let model = UpdateModel(pr: pr, flow: flow())
        try show(FakeBranch(approvers: ["reviewer-b", "reviewer-d"]))
        await model.open()
        try answer(took, then: FakeBranch(approvers: ["reviewer-b", "reviewer-d"]).updated)
        await model.act(.update, click: UserClick())
        expectEqual(model.approvals, ["Approved by reviewer-b, reviewer-d"])
        try show(FakeBranch(approvers: ["reviewer-d"]).updated)
        await model.polled()
        expectEqual(
            model.approvals, ["Approved by reviewer-d", "No longer approved by reviewer-b"])
        github.answers[BranchQueries.nowName] = .failure(.timedOut)
        await model.polled()
        expectEqual(model.approvals, ["Couldn\u{2019}t check the approvals"])
        #expect(model.status == "Updated with main." && model.action == nil)
    }

    // The first read is still on its way when the sheet needs a newer one.
    @Test func anOlderReadIsNeverTheAnswer() async throws {
        let model = UpdateModel(pr: pr, flow: flow())
        let gate = TestSignal()
        github.queued[BranchQueries.nowName] = [.success(try FakeBranch().answer())]
        try show(FakeBranch().with("b", "a", by: "reviewer-b"))
        github.onRead = { _ in _ = await gate.value(within: testWaitLimit) }
        let first = Task { await model.open() }
        await waitUntil { github.calls.count == 1 }
        await model.open()
        #expect(model.shown == nil && !model.canAct)
        gate.send()
        await first.value
        #expect(model.shown?.head.hex == FakeBranch.hex("b") && model.canAct)
        expectEqual(model.commits.count, 2)
    }

    // Somebody pushed, or changed the target, while the sheet was open. Nothing goes, it says who,
    // and the sheet shows the new state, which takes a click of its own.
    @Test func aPushWhileItIsOpenSendsNothing() async throws {
        let model = UpdateModel(pr: pr, flow: flow())
        await model.open()
        let pushed = FakeBranch().with("b", "a", by: "reviewer-b")
        try show(pushed)
        // A look at GitHub meanwhile doesn't put another commit under your click.
        await model.polled()
        expectEqual(model.shown?.head.hex, FakeBranch.hex("a"))
        await model.act(.update, click: UserClick())
        #expect(sent.isEmpty)
        expectEqual(
            model.status, "This branch has a new commit by reviewer-b, so nothing was sent.")
        #expect(model.shown?.head.hex == FakeBranch.hex("b") && model.canAct)

        var moved = pushed
        moved.target = "develop"
        try show(moved)
        await model.act(.update, click: UserClick())
        #expect(sent.isEmpty && model.effects.first?.contains("latest develop into") == true)
        expectEqual(model.status, "This pull request now goes into develop, so nothing was sent.")

        try answer(took, then: moved.with("e", "bd", by: "viewer-a"))
        await model.act(.update, click: UserClick())
        #expect(sent.map(\.hex) == [FakeBranch.hex("b")] && model.updated != nil)
    }

    // After a lost answer the button only looks, also in a sheet that's opened again, and a click
    // that was still meant for it never sends.
    @Test func anUncertainAnswerIsNeverSentAgainByItself() async throws {
        let flow = flow()
        let first = UpdateModel(pr: pr, flow: flow)
        await first.open()
        try answer(.failure(.timedOut), then: FakeBranch())
        await first.act(.update, click: UserClick())
        #expect(first.status == "Update not confirmed." && first.action == .checkAgain)
        first.closed()

        let model = UpdateModel(pr: pr, flow: flow)
        await model.open()
        #expect(model.status == "Update not confirmed." && model.action == .checkAgain)
        // It's off while it looks, so a few quick clicks are one.
        let reads = github.calls.count
        github.onRead = { _ in
            #expect(!model.canAct)
            await model.act(.checkAgain, click: UserClick())
        }
        await model.act(.checkAgain, click: UserClick())
        github.onRead = nil
        #expect(github.calls.count == reads + 1 && model.canAct)
        await model.act(.update, click: UserClick())
        #expect(sent.count == 1 && model.action == .checkAgain)

        // A look at GitHub ends it just before a click on Check again.
        time.record(Workspace.now.addingTimeInterval(40))
        await flow.check()
        #expect(model.action == .update && !model.canAct)
        await model.act(.checkAgain, click: UserClick())
        await model.act(.update, click: UserClick())
        expectEqual(sent.count, 1)
        await model.resultChanged()
        expectEqual(model.status, "The branch still hasn't changed. You can try again.")
        try answer(took, then: FakeBranch().updated)
        await model.act(.update, click: UserClick())
        #expect(sent.count == 2 && model.updated != nil)
        // Overview still needs it, and the next sheet starts afresh.
        model.closed()
        #expect(flow.results[pr] != nil)
        await UpdateModel(pr: pr, flow: flow).open()
        #expect(flow.results.isEmpty)
    }

    // With nothing to update there's no button, and it says why. What can change gets Try again.
    @Test func withNothingToUpdateItSaysWhy() async throws {
        let reasons: [(String, Any, UpdateHold, UpdateModel.Action?)] = [
            ("stack", ["baseRefName": "main"], .stack, nil),
            ("mergeable", "CONFLICTING", .conflicts("main"), nil),
            ("viewerDidAuthor", false, .notYours, nil),
            ("mergeable", "UNKNOWN", .checking, .tryAgain),
        ]
        for (field, value, hold, action) in reasons {
            try show(FakeBranch(fields: [field: value]))
            let model = UpdateModel(pr: pr, flow: flow())
            await model.open()
            #expect(model.reason == hold.message && model.effects.isEmpty)
            expectEqual(model.action, action)
        }
        github.answers[BranchQueries.nowName] = .failure(.timedOut)
        let model = UpdateModel(pr: pr, flow: flow())
        await model.open()
        expectEqual(model.reason?.hasPrefix("Couldn\u{2019}t load the branch. "), true)
        #expect(model.action == .tryAgain && model.canAct)
        try show(FakeBranch())
        github.answers[BranchQueries.incomingName] = .failure(.timedOut)
        await model.act(.tryAgain, click: UserClick())
        #expect(model.incomingTitle == "Commits unavailable" && model.canAct && sent.isEmpty)
    }

    // MARK: - The window

    private func head(_ workspace: Workspace, _ status: MergeStatus) {
        workspace.head.status = status
        workspace.head.read.mergeable = .mergeable
        workspace.head.canUpdate = true
        workspace.head.hasQueue = false
        workspace.source.list.account = "USER-A"
    }

    // The menu item and the button in Overview are there for your own branch that's behind. When
    // they aren't, the item says why, and so does Overview when it says that the branch is behind.
    @Test func itIsOfferedWhereItCanAct() async throws {
        let workspace = try Workspace()
        head(workspace, .behind)
        let review = workspace.window()
        defer { review.window.close() }
        let page = workspace.page
        // Switched off, so there's no button and nothing about it in Overview.
        await workspace.poll()
        #expect(page.branchOffer == .switchedOff && page.branchNote == nil)
        #expect(!review.menuState.can(.updateBranch))
        expectEqual(
            review.menuState.title(.updateBranch), "Update Branch (off in this version)")
        // Bifrost isn't watching GitHub.
        workspace.links.updater = { nil }
        #expect(page.branchOffer == nil && !review.menuState.can(.updateBranch))
        let flow = flow(sends: false)
        workspace.links.updater = { flow }
        await workspace.poll()
        #expect(page.branchOffer == .offered && page.branchNote == nil)
        #expect(review.menuState.can(.updateBranch))
        expectEqual(review.menuState.title(.updateBranch), "Update Branch\u{2026}")

        workspace.head.canUpdate = false
        await workspace.poll()
        #expect(!review.menuState.can(.updateBranch))
        expectEqual(review.menuState.title(.updateBranch), "Update Branch (not allowed)")
        expectEqual(page.branchNote, "You can't update this branch on GitHub.")
        // Up to date, so there's nothing to say about it in Overview.
        workspace.head.status = .clean
        await workspace.poll()
        #expect(page.branchNote == nil)
        expectEqual(
            review.menuState.title(.updateBranch), "Update Branch (up to date, or not allowed)")
        head(workspace, .behind)
        workspace.source.list.account = "viewer-b"
        await workspace.poll()
        expectEqual(page.branchOffer, .held(.notYours))
        expectEqual(page.branchNote, UpdateHold.notYours.message)
    }

    // After an update the page is from before it until it has read again. "Behind main", the button
    // and "Updated with main." never stand there together, also when the sheet was closed while the
    // update went, and when main moves on later.
    @Test(arguments: [false, true])
    func theNoteIsOnlyThereWhileItIsTrue(closesEarly: Bool) async throws {
        let workspace = try Workspace()
        head(workspace, .behind)
        let flow = flow()
        workspace.links.updater = { flow }
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        let page = workspace.page
        let model = UpdateModel(pr: pr, flow: flow)
        await model.open()
        try answer(took, then: FakeBranch().updated)
        let landed = github.onWrite
        github.onWrite = {
            await landed?($0)
            expectEqual(page.branchNote, "Updating\u{2026}")
            if closesEarly { model.closed() }
        }
        await model.act(.update, click: UserClick())
        if !closesEarly { model.closed() }
        #expect(page.branchOffer == .updated && page.isFromBeforeUpdate)
        expectEqual(page.branchNote, "Updated with main.")
        expectEqual(review.menuState.title(.updateBranch), "Update Branch (just updated)")

        // The page has caught up.
        workspace.head.read.head = try #require(CommitID(FakeBranch.hex("e")))
        workspace.head.status = .clean
        workspace.head.canUpdate = false
        await workspace.poll()
        #expect(!page.isFromBeforeUpdate && page.branchOffer == .held(.unavailable))
        expectEqual(page.branchNote, "Updated with main.")
        // main moves on, first with nothing you could do about it.
        workspace.head.status = .behind
        await workspace.poll()
        expectEqual(page.branchNote, UpdateHold.notAllowed.message)
        workspace.head.canUpdate = true
        await workspace.poll()
        #expect(page.branchOffer == .offered && page.branchNote == nil)
        // Somebody pushes on top.
        workspace.head.read.head = try #require(CommitID(FakeBranch.hex("f")))
        workspace.head.status = .clean
        workspace.head.canUpdate = false
        await workspace.poll()
        #expect(page.branchOffer == .held(.unavailable) && page.branchNote == nil)
    }

    // The button in Overview opens the sheet. With the switch off nothing could go from it.
    @Test func theSheetOpensOverTheWindow() async throws {
        let workspace = try Workspace()
        head(workspace, .behind)
        let flow = flow(sends: false)
        workspace.links.updater = { flow }
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        workspace.page.updateBranch()
        await review.updating?.value
        let model = try #require(review.update)
        #expect(review.sheet != nil && model.pr == pr && model.canAct)
        #expect(!review.menuState.can(.updateBranch))
        await model.act(.update, click: UserClick())
        #expect(model.status == "Updating is off in this version." && sent.isEmpty)
        #expect(review.run(.closePanel))
        #expect(review.sheet == nil && review.update == nil && flow.results.isEmpty)
    }

    // With BIFROST_PICTURES=1, what the sheet and its row look like, for a person to look at.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let workspace = try Workspace()
        head(workspace, .behind)
        let flow = flow()
        workspace.links.updater = { flow }
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        let model = UpdateModel(pr: pr, flow: flow)
        await model.open()
        try save(UpdateSheet(model: model, page: workspace.page) {}, "update-before")
        try answer(took, then: FakeBranch().updated)
        await model.act(.update, click: UserClick())
        try save(UpdateSheet(model: model, page: workspace.page) {}, "update-after")
        try save(OverviewView(page: workspace.page).frame(width: 640, height: 420), "update-row")
    }

    private func save(_ view: some View, _ name: String) throws {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try #require(Snapshot.image(of: host, background: .windowBackgroundColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }
}
