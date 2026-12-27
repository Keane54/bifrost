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

// Ready for review in the review window (docs/behaviour/review-window.md, "A draft pull request"):
// what the main button says and does until its sheet is up, what that says, and what a click on it
// sends. OwnChangesTests has the write.
@MainActor
@Suite("Ready for review in the window", .serialized, .testTimeLimit, .tags(.window))
struct ReadyModelTests {
    let workspace: Workspace
    let github = FakeGitHub()
    private let own: OwnChanges
    private let time = Time()
    private let pr: PRKey
    private var page: ReviewPage { workspace.page }

    @MainActor private final class Time { var now = Workspace.now }

    init() throws {
        workspace = try Workspace()
        pr = try Workspace.key(1)
        own = OwnChanges(
            sends: true, github: GitHubClient(access: github), turns: PRTurns(),
            now: { [time] in time.now })
        workspace.source.list.account = "user-a"
        workspace.links.ownChanges = { [own] in own }
        var row = try Workspace.row(1)
        (row.isYours, row.isDraft) = (true, true)
        workspace.source.list.queue = PRQueue([row])
    }

    // What GitHub says about the draft.
    func draft(_ isDraft: Bool = true, asked: [String] = ["user-b"]) throws {
        let nodes = asked.map { ["requestedReviewer": ["__typename": "User", "login": $0]] }
        github.answers[OwnQueries.draftName] = .success(
            try JSONSerialization.data(withJSONObject: [
                "data": [
                    "repository": [
                        "pullRequest": [
                            "id": "PR_1", "state": "OPEN", "isDraft": isDraft,
                            "viewerCanUpdate": true,
                            "reviewRequests": ["totalCount": asked.count, "nodes": nodes],
                        ]
                    ]
                ]
            ]))
    }

    private var writes: Int {
        github.calls.count { if case .write = $0 { true } else { false } }
    }

    private func says(isDraft: Bool) -> Result<Data, GitHubError> {
        .success(
            Data(
                """
                {"data":{"markPullRequestReadyForReview":{"pullRequest":
                {"id":"PR_1","isDraft":\(isDraft)}}}}
                """.utf8))
    }

    let write = "markPullRequestReadyForReview"

    // Opens the pull request, and waits until the button has the name.
    func load(_ button: String = "Ready for review") async {
        page.open(pr)
        await waitUntil { page.mainAction?.text == button && page.mainAction?.isOn == true }
    }

    private func press() throws { page.press(try #require(page.mainAction)) }

    func open(_ review: ReviewWindow) async throws -> ReadyModel {
        page.press(try #require(([page.mainAction] + page.otherActions).compactMap(\.self).first {
            $0.press == .go(.makeReady)
        }))
        await review.readyRead?.value
        return try #require(review.ready)
    }

    // MARK: - The main button

    // Somebody who sees nothing happen clicks again.
    @Test func reloadTwiceMakesNothingReady() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        await load("Reload reviewers")
        #expect(page.ready.isDraft && page.mainAction?.tip == ReadyText.unread)
        try draft(asked: [])
        try press()
        let waiting = try #require(page.mainAction)
        #expect(!waiting.isOn && waiting.tip == "Loading" && waiting.text == "Reload reviewers")
        page.press(waiting)
        await page.ready.reading?.value
        expectEqual(page.mainAction?.text, "Ready for review")
        expectEqual(page.ready.note, "No reviewers. GitHub asks any code owners.")
        try press()
        await review.readyRead?.value
        #expect(writes == 0 && review.ready != nil)
    }

    // The button is grey for as long as you wait, and comes back when that got nowhere either.
    @Test func reloadThatFailsComesBack() async throws {
        await load("Reload reviewers")
        try press()
        #expect(page.mainAction?.isOn == false)
        await page.ready.reading?.value
        #expect(page.mainAction?.isOn == true && page.mainAction?.press == .readAgain)
    }

    // With something in your draft that's what comes first, and this is in More.
    @Test func moreOpensTheSameSheet() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        try draft()
        await load()
        workspace.review.draft.summary = "Ready"
        #expect(page.mainAction?.press == .go(.submit))
        let model = try await open(review)
        #expect(model.canAct && model.action == .make && writes == 0)
    }

    // MARK: - The sheet

    @Test func itSaysWhoIsAskedBeforeTheClick() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        try draft(asked: ["user-b", "user-c"])
        await load()
        expectEqual(page.ready.note, "Asks user-b and user-c to review, and any code owners")
        let model = try await open(review)
        #expect(review.sheet != nil && model.status == nil && model.reason == nil)
        let sheet = hosted(
            ReadySheet(model: model, account: "user-a") {}, NSSize(width: 540, height: 300))
        defer { sheet.close() }
        let host = try #require(sheet.contentView)
        await waitUntil { host.element("user-b and user-c") != nil }
        #expect(host.element("Cancel") != nil && writes == 0)
        github.answers[write] = says(isDraft: false)
        github.onWrite = { _ in try? draft(false) }
        // One click is one write, whatever comes after it.
        for _ in 0..<2 {
            #expect(host.element("Ready for review") != nil)
            press("Ready for review", in: host)
        }
        await waitUntil { review.ready == nil }
        #expect(writes == 1 && review.sheet == nil)
        // The list only knows with the next look at GitHub.
        await waitUntil { !page.ready.isDraft }
        #expect(page.ready.offer == nil && page.ready.note == nil)
    }

    // The title of the sheet has the same words, and isn't a button.
    private func press(_ name: String, in host: NSView) {
        var next: [AnyObject] = [host]
        while let item = next.popLast() {
            let label = item.accessibilityLabel?() ?? nil
            if label == name, item.accessibilityRole?() == .button {
                _ = item.accessibilityPerformPress?()
                return
            }
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        Issue.record("There's no button \(name)")
    }

    // Somebody else is asked by the time you click. Nothing goes, the sheet has the new names, and
    // the next click is for those.
    @Test func theClickIsForTheNamesOnTheScreen() async throws {
        try draft()
        let model = ReadyModel(pr: pr, known: nil, changes: own)
        #expect(!model.canAct)
        await model.open()
        expectEqual(model.shown?.asked, ["user-b"])
        try draft(asked: ["user-b", "user-c"])
        await model.act(.make, click: UserClick())
        #expect(writes == 0 && model.status == OwnChangeResult.asksOthers(nil).message)
        #expect(model.shown?.asked == ["user-b", "user-c"] && model.canAct)
        github.answers[write] = .failure(.refused("No"))
        await model.act(.make, click: UserClick())
        #expect(writes == 1 && model.status == GitHubError.refused("No").message)
        #expect(model.action == .make && model.canAct)
        // What it said was in the sheet, so Overview doesn't have to say it again.
        model.closed()
        expectEqual(own.results[OwnChanges.Place(pr)], nil)
    }

    // Check again becomes Ready for review in the same place. A click that was meant for the first
    // only looks, and the other one is off until the sheet has read how it is.
    @Test func checkAgainNeverSends() async throws {
        try draft()
        let model = ReadyModel(pr: pr, known: nil, changes: own)
        await model.open()
        github.answers[write] = .failure(.timedOut)
        await model.act(.make, click: UserClick())
        #expect(model.action == .checkAgain && model.canAct && writes == 1)
        await model.act(.checkAgain, click: UserClick())
        #expect(model.action == .checkAgain && model.canAct)
        time.now += Submission.settleTime
        // A poll settles it right before the click.
        await own.check()
        #expect(model.action == .make && !model.canAct)
        await model.act(.checkAgain, click: UserClick())
        await model.act(.make, click: UserClick())
        expectEqual(writes, 1)
        await model.resultChanged()
        #expect(model.canAct && model.status == OwnChangeResult.notThere.message)
        expectEqual(model.reason, nil)
    }

    // The same in the bar, whose button then opens the sheet.
    @Test func checkDraftStatusNeverSends() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        try draft()
        await load()
        let model = try await open(review)
        github.answers[write] = .failure(.timedOut)
        await model.act(.make, click: UserClick())
        #expect(review.run(.closePanel) && review.ready == nil)
        #expect(page.mainAction?.text == "Check draft status" && page.mainAction?.isOn == true)
        time.now += Submission.settleTime
        try press()
        let waiting = try #require(page.mainAction)
        #expect(!waiting.isOn && waiting.tip == "Loading" && waiting.press == .checkAgain)
        page.press(waiting)
        await page.ready.checking?.value
        expectEqual(page.mainAction?.press, .go(.makeReady))
        try press()
        await review.readyRead?.value
        #expect(writes == 1 && review.ready?.action == .make)
    }

    @Test func itSaysWhyThereIsNothingToClick() async throws {
        let model = ReadyModel(pr: pr, known: nil, changes: own)
        await model.open()
        #expect(model.action == .tryAgain && model.canAct && model.status == nil)
        #expect(model.reason?.hasPrefix(ReadyText.unread + ".") == true)
        // Somebody did it on GitHub.
        try draft(false)
        await model.act(.tryAgain, click: UserClick())
        #expect(model.action == nil && model.reason == "Already ready for review")
        expectEqual(writes, 0)
    }
}
