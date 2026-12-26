// With BIFROST_PICTURES=1 these save what merging looks like in the review window, in each of its
// states, to .build/pictures/merge, for a person to look at beside the design.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite(
    .serialized, .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct MergePictures {
    private static let title = "Return the brand of the card with a saved payment method (#1279)"
    private static let commits = """
        * Return the brand of the card with a saved payment method

        The API only gave the last four digits, so the app had nothing to pick the logo with.

        * Add the brand to the fixtures
        """

    private func make(_ change: (inout FakeMerge) -> Void = { _ in }) async throws -> MergeFixture {
        let queue = try PictureQueue.make()
        let row = try #require(queue.rows.first { $0.id.number == 1279 })
        let f = try await MergeFixture(row.id, in: queue)
        f.offer?.methods = [.merge, .squash, .rebase]
        f.workspace.head.read.author = "user-a"
        f.workspace.head.read.headRef = "card-brand"
        f.workspace.head.read.mergeable = .mergeable
        var merge = FakeMerge(
            fields: ["headRefName": "card-brand", "commits": ["totalCount": 1]],
            repository: ["rebaseMergeAllowed": true], approvers: ["refunds-developer"], open: 0)
        change(&merge)
        try f.github(merge)
        f.github.answers[MergeQueries.messagesName] = .success(
            try FakeMerge.messages([
                "mergeTitle": "Merge pull request #1279 from example/card-brand",
                "mergeBody": "Return the brand of the card with a saved payment method",
                "squashTitle": Self.title, "squashBody": Self.commits,
            ]))
        await f.poll()
        return f
    }

    private func save(_ f: MergeFixture, _ name: String, width: CGFloat = 1280) async throws {
        f.review.window.setContentSize(NSSize(width: width, height: 800))
        _ = try? await f.page.facts.headRead?.value
        _ = await f.page.facts.talkRead?.value
        await f.review.settle { f.review.split.content.section == f.page.section }
        f.review.window.layoutIfNeeded()
        let back = try #require(Snapshot.image(of: f.review.split.view, background: .black))
        var image = back
        if let model = f.review.merge {
            image = try await SheetPicture.image(
                of: MergeSheet(model: model, title: f.page.row?.title, lastPoll: { nil }) {},
                over: back, width: width)
        }
        let folder = try Repo.root().appending(path: ".build/pictures/merge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    @Test func theButtons() async throws {
        for (name, hasQueue) in [("ready", false), ("queue", true), ("queue-unknown", nil)] {
            let f = try await make()
            defer { f.review.window.close() }
            f.workspace.head.hasQueue = hasQueue
            await f.poll()
            try await save(f, "overview-\(name)")
            f.page.section = .files
            try await save(f, "bar-\(name)")
        }
        let f = try await make()
        defer { f.review.window.close() }
        try await save(f, "overview-ready-narrow", width: 900)
    }

    @Test func theSheet() async throws {
        let f = try await make()
        defer { f.review.window.close() }
        f.github.onRead = { [weak f] name in
            guard let f, name == MergeQueries.messagesName else { return }
            f.github.onRead = nil
            try? await save(f, "sheet-loading-message")
        }
        let model = try await f.open()
        try await save(f, "sheet-squash")
        try await save(f, "sheet-narrow", width: 900)
        model.choose(.merge)
        try await save(f, "sheet-merge-commit")
        model.choose(.rebase)
        try await save(f, "sheet-rebase")
        model.choose(.squash)
        f.github.onWrite = { [weak f] _ in
            guard let f else { return }
            try? await save(f, "sheet-merging")
        }
        await model.act(.merge, click: UserClick())
        try await save(f, "merged")
    }

    @Test func theCommit() async throws {
        let f = try await make()
        defer { f.review.window.close() }
        let model = try await f.open()
        model.type(title: "Return the card's brand (#1279)")
        model.type(body: "")
        try await save(f, "sheet-edited")
        model.type(title: "")
        try await save(f, "sheet-empty-title")
        model.type(title: String(repeating: "A title for more than one line ", count: 4))
        let commits = (1...60).map { "* Commit \($0) of a long branch" }
        model.type(body: commits.joined(separator: "\n"))
        try await save(f, "sheet-long")
    }

    @Test func oneMethod() async throws {
        let f = try await make { $0.rulesets = [["SQUASH"]] }
        defer { f.review.window.close() }
        _ = try await f.open()
        try await save(f, "sheet-one-method")
    }

    @Test func whatStopsIt() async throws {
        for (name, fields): (String, [String: Any]) in [
            ("not-ready", ["mergeStateStatus": "BLOCKED"]),
            ("queue", ["isMergeQueueEnabled": true]),
            ("queue-unknown", ["isMergeQueueEnabled": NSNull()]),
        ] {
            let f = try await make { $0.fields.merge(fields) { $1 } }
            defer { f.review.window.close() }
            _ = try await f.open()
            try await save(f, "sheet-\(name)")
        }
        let open = try await make { ($0.open, $0.approvers) = (2, []) }
        defer { open.review.window.close() }
        open.github.answers[MergeQueries.messagesName] = .failure(.timedOut)
        open.note = "Checks started before the target changed to main."
        _ = try await open.open()
        try await save(open, "sheet-open-conversations-no-title")
    }

    @Test func howItWent() async throws {
        let refused = GitHubError.refused(
            "Base branch was modified. Review and try the merge again.")
        for (name, error) in [("refused", refused), ("not-confirmed", .timedOut)] {
            let f = try await make()
            defer { f.review.window.close() }
            f.github.answers["mergePullRequest"] = .failure(error)
            await (try f.open()).act(.merge, click: UserClick())
            try await save(f, "sheet-\(name)")
            f.review.endSheet()

            let closed = try await make()
            defer { closed.review.window.close() }
            closed.github.answers["mergePullRequest"] = .failure(error)
            closed.github.onWrite = { [weak closed] _ in closed?.review.endSheet() }
            await (try closed.open()).act(.merge, click: UserClick())
            try await save(closed, "overview-\(name)")
        }
    }
}
