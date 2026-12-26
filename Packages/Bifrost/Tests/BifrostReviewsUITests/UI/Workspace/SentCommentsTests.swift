import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What you can change about what's on GitHub already, in the review window
// (docs/behaviour/review-window.md, "Changing what you've sent" and "A draft pull request").
@Suite("changing what you've sent", .testTimeLimit)
@MainActor
struct SentCommentsTests {
    private let workspace: Workspace
    private let github = FakeGitHub()
    private let own: OwnChanges
    private let time = Time()

    @MainActor private final class Time { var now = Workspace.now }
    private let pr: PRKey
    private let mine: NodeID
    private let theirs: NodeID
    private var sent: SentComments { workspace.page.sent }
    private var ready: ReadyForReview { workspace.page.ready }
    private var writing: ReviewWriting { workspace.page.writing }
    private var edit: CommentEdit? { sent.edit(of: mine) }

    init() throws {
        workspace = try Workspace()
        pr = try Workspace.key(1)
        mine = try #require(NodeID("C1"))
        theirs = try #require(NodeID("C2"))
        own = OwnChanges(
            sends: true, github: GitHubClient(access: github), turns: PRTurns(),
            now: { [time] in time.now })
        workspace.source.list.account = "user-a"
        workspace.links.ownChanges = { [own] in own }
        try onGitHub("Teh end")
    }

    // The conversation as GitHub has it, for the window and for OwnChanges.
    private func onGitHub(_ body: String?) throws {
        func comment(_ id: NodeID, _ author: String, _ body: String) -> PRComment {
            PRComment(
                id: id, databaseID: 1,
                author: Author(login: author, isBot: false, association: .member), body: body,
                createdAt: Workspace.now)
        }
        let first = body.map { [comment(mine, "User-A", $0)] } ?? []
        workspace.talk.threads = [
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID("T1")), resolved: false, path: "Sources/File0.swift",
                    line: 4, comments: first + [comment(theirs, "user-b", "Why?")]),
                isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right,
                viewerCanResolve: true)
        ]
        let nodes: [Any] =
            body.map {
                [
                    [
                        "id": mine.text, "body": $0, "state": "SUBMITTED", "viewerDidAuthor": true,
                        "viewerCanUpdate": true, "viewerCanDelete": true,
                    ]
                ]
            } ?? [NSNull()]
        github.answers[OwnQueries.commentsName] = .success(
            try JSONSerialization.data(withJSONObject: ["data": ["nodes": nodes]]))
    }

    private func load() async throws {
        workspace.page.open(pr)
        await waitUntil { sent.canEdit(mine) }
    }

    private func write(_ text: String) throws -> CommentEdit {
        sent.edit(mine)
        let id = try #require(edit?.id)
        expectEqual(writing.focus, id)
        sent.type(id, text)
        return try #require(edit)
    }

    private var writes: Int {
        github.calls.count { if case .write = $0 { true } else { false } }
    }

    // MARK: - Comments

    @Test func onlyYourOwnCommentsHaveTheButtons() async throws {
        try await load()
        #expect(sent.canEdit(mine) && sent.canDelete(mine))
        #expect(!sent.canEdit(theirs) && !sent.canDelete(theirs))
        sent.edit(theirs)
        #expect(sent.edits.isEmpty)
    }

    @Test func switchedOffThereIsNothingToClickAndNothingIsRead() async throws {
        workspace.links.ownChanges = nil
        workspace.source.list.queue = PRQueue([try draftRow()])
        workspace.page.open(pr)
        await workspace.poll()
        #expect(!sent.canEdit(mine) && !sent.canDelete(mine))
        #expect(ready.isDraft && ready.button == nil && ready.note == nil)
        #expect(github.calls.isEmpty)
    }

    // An error there costs the buttons until the next look, and nothing else.
    @Test func rightsThatDoNotLoadAreAskedForAgain() async throws {
        let answer = github.answers[OwnQueries.commentsName]
        github.answers[OwnQueries.commentsName] = .failure(.timedOut)
        workspace.page.open(pr)
        await waitUntil { !github.calls.isEmpty }
        await sent.reading?.value
        #expect(!sent.canEdit(mine) && workspace.page.facts.talk?.value != nil)
        github.answers[OwnQueries.commentsName] = answer
        await workspace.poll()
        await waitUntil { sent.canEdit(mine) }
    }

    @Test func whatYouTypeIsKeptAndOnlyAChange() async throws {
        try await load()
        let one = try write("The en")
        #expect(workspace.review.edits == [one] && workspace.review.draft == ReviewDraft())
        #expect(writing.isAnswering(try #require(NodeID("T1"))))
        sent.close(one.id)
        #expect(edit == one && !sent.isOpen(one) && writing.focus == nil)
        workspace.page.open(try Workspace.key(2))
        #expect(sent.edits.isEmpty)
        try await load()
        expectEqual(edit, one)
        sent.edit(mine)
        expectEqual(sent.edits.count, 1)
        sent.discard(one.id)
        #expect(edit == nil)
        workspace.page.files.undo.undo()
        expectEqual(edit, one)
        sent.type(one.id, "Teh end")
        sent.close(one.id)
        #expect(edit == nil && writes == 0)
    }

    @Test func updatingSendsItOnceAndClearsTheBox() async throws {
        try await load()
        let one = try write("The end")
        github.answers["updatePullRequestReviewComment"] = .success(
            Data(
                """
                {"data":{"updatePullRequestReviewComment":{"pullRequestReviewComment":
                {"id":"C1","body":"The end"}}}}
                """.utf8))
        github.onWrite = { _ in try? onGitHub("The end") }
        sent.save(one, over: nil, click: UserClick())
        sent.save(one, over: nil, click: UserClick())
        await waitUntil { edit == nil && !sent.isBusy(mine) }
        #expect(writes == 1 && sent.message(mine) == nil && !sent.isOpen(one))
        expectEqual(sent.text(mine), "The end")
    }

    // It has gone, but the conversation still has the old words. Your box stays until they're read
    // again, or it would look as if nothing had happened.
    @Test func theOldWordsAreNotUpAgainAfterAnUpdate() async throws {
        try await load()
        let one = try write("The end")
        github.answers["updatePullRequestReviewComment"] = .success(
            Data(
                """
                {"data":{"updatePullRequestReviewComment":{"pullRequestReviewComment":
                {"id":"C1","body":"The end"}}}}
                """.utf8))
        let talk = workspace.links.talk
        var tries = 0
        github.onWrite = { [workspace] _ in
            try? onGitHub("The end")
            workspace.links.talk = { _ in
                tries += 1
                throw GitHubError.timedOut
            }
        }
        sent.save(one, over: nil, click: UserClick())
        await waitUntil { workspace.page.facts.isTalkOld }
        #expect(edit?.text == "The end" && sent.isBusy(mine) && sent.isOpen(one))
        // It doesn't ask over and over until then.
        let before = tries
        for _ in 0..<50 { await Task.yield() }
        expectEqual(tries, before)
        workspace.links.talk = talk
        await workspace.poll()
        await waitUntil { edit == nil && !sent.isBusy(mine) }
        #expect(writes == 1 && sent.text(mine) == "The end")
    }

    // By the time the answer comes you can be writing in another box.
    @Test(arguments: [false, true])
    func theAnswerTakesTheKeyboardOnlyFromItsOwnBox(_ hasIt: Bool) async throws {
        try await load()
        let one = try write("The end")
        writing.tookFocus(one.id)
        writing.hasKeyboard = { $0 == one.id && hasIt }
        var left = 0
        writing.leave = { left += 1 }
        github.answers["updatePullRequestReviewComment"] = .success(
            Data(
                """
                {"data":{"updatePullRequestReviewComment":{"pullRequestReviewComment":
                {"id":"C1","body":"The end"}}}}
                """.utf8))
        github.onWrite = { _ in try? onGitHub("The end") }
        sent.save(one, over: nil, click: UserClick())
        await waitUntil { edit == nil && !sent.isBusy(mine) }
        #expect(!sent.isOpen(one) && left == (hasIt ? 1 : 0))
    }

    // Both are shown, and only a click on the button that says so replaces the other one.
    @Test func aCommentThatChangedMeanwhileIsShownBesideYours() async throws {
        try await load()
        let one = try write("The end")
        try onGitHub("The very end")
        sent.save(one, over: nil, click: UserClick())
        await waitUntil { sent.theirs(one) == "The very end" && !sent.isBusy(mine) }
        #expect(writes == 0 && edit == one)
        github.answers["updatePullRequestReviewComment"] = .failure(.refused("No"))
        sent.save(one, over: "The very end", click: UserClick())
        await waitUntil { writes == 1 && !sent.isBusy(mine) }
        #expect(sent.message(mine) == GitHubError.refused("No").message && edit == one)
    }

    @Test func aCommentThatWentLeavesYourWordsInTheDraft() async throws {
        try await load()
        let one = try write("The end")
        #expect(sent.lost.isEmpty)
        try onGitHub(nil)
        await workspace.poll()
        await waitUntil { sent.lost == [one] }
        sent.discard(one.id)
        #expect(sent.lost.isEmpty)
    }

    @Test func deletingTakesTheWordsInTheQuestion() async throws {
        try await load()
        sent.delete(mine, text: "Other words", click: UserClick())
        await waitUntil { sent.message(mine) == OwnChangeResult.changed("").message }
        expectEqual(writes, 0)
        // Edit starts from the words of now, and what was said about the other click is gone.
        sent.edit(mine)
        let again = try #require(edit)
        #expect(sent.message(mine) == nil && sent.theirs(again) == nil)
        sent.close(again.id)
        github.answers["deletePullRequestReviewComment"] = .success(
            Data(#"{"data":{"deletePullRequestReviewComment":{"clientMutationId":null}}}"#.utf8))
        github.onWrite = { _ in try? onGitHub(nil) }
        sent.delete(mine, text: try #require(sent.text(mine)), click: UserClick())
        await waitUntil { sent.text(mine) == nil }
        #expect(writes == 1 && !sent.canDelete(mine))
        let long = SentText.question(String(repeating: "a", count: 500))
        #expect(long.contains("a\u{2026}\n") && long.hasSuffix("undone."))
    }

    // MARK: - A draft

    private func draftRow() throws -> PRQueueRow {
        PRQueueRow(
            id: pr, group: .waiting, title: "Change 1", author: "user-a", isYours: true,
            isDraft: true, reason: PRReason("Checks failed"))
    }

    private func draft(_ isDraft: Bool, asked: [String] = ["user-b", "user-c"]) throws {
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

    @Test func aDraftSaysWhoIsAskedBeforeTheClick() async throws {
        workspace.source.list.queue = PRQueue([try draftRow()])
        try draft(true)
        workspace.page.open(pr)
        await waitUntil { ready.button == "Ready for review" }
        expectEqual(ready.note, "Asks user-b and user-c to review, and any code owners")
        github.answers["markPullRequestReadyForReview"] = .success(
            Data(
                """
                {"data":{"markPullRequestReadyForReview":{"pullRequest":
                {"id":"PR_1","isDraft":false}}}}
                """.utf8))
        github.onWrite = { _ in try? draft(false) }
        ready.make(click: UserClick())
        ready.make(click: UserClick())
        await waitUntil { !ready.isDraft }
        // The list only knows with the next look at GitHub.
        #expect(writes == 1 && ready.button == nil && ready.note == nil)
    }

    // The names that are up are the ones the next click is for, also after one that failed.
    @Test func theClickIsForTheNamesOnTheScreen() async throws {
        workspace.source.list.queue = PRQueue([try draftRow()])
        try draft(true, asked: ["user-b"])
        workspace.page.open(pr)
        await waitUntil { ready.button != nil }
        try draft(true)
        ready.make(click: UserClick())
        await ready.making?.value
        #expect(writes == 0 && ready.message == OwnChangeResult.asksOthers(nil).message)
        expectEqual(ready.note, "Asks user-b and user-c to review, and any code owners")
        github.answers["markPullRequestReadyForReview"] = .failure(.refused("No"))
        ready.make(click: UserClick())
        await ready.making?.value
        #expect(writes == 1 && ready.message == GitHubError.refused("No").message)
        expectEqual(ready.note, "Asks user-b and user-c to review, and any code owners")
    }

    // A poll can end the doubt right before the click on Check again. That click still only looks.
    @Test func checkAgainOnADraftNeverSends() async throws {
        workspace.source.list.queue = PRQueue([try draftRow()])
        try draft(true)
        workspace.page.open(pr)
        await waitUntil { ready.button != nil }
        github.answers["markPullRequestReadyForReview"] = .failure(.timedOut)
        ready.make(click: UserClick())
        await ready.making?.value
        #expect(ready.isInDoubt && ready.button == "Check again")
        ready.checkAgain()
        await ready.making?.value
        #expect(ready.isInDoubt)
        time.now += Submission.settleTime
        await own.check()
        #expect(!ready.isInDoubt && ready.button == "Ready for review")
        ready.checkAgain()
        await ready.making?.value
        #expect(writes == 1 && ready.message == OwnChangeResult.notThere.message)
    }

    @Test func aDraftThatDoesNotLoadHasNoButton() async throws {
        workspace.source.list.queue = PRQueue([try draftRow()])
        workspace.page.open(pr)
        await waitUntil { ready.couldNotRead }
        #expect(ready.isDraft && ready.button == nil)
        try draft(true, asked: [])
        ready.read()
        await waitUntil { ready.button != nil }
        expectEqual(ready.note, "No reviewers. GitHub asks any code owners.")
    }

    // Somebody else's says it's a draft, and that's all.
    @Test func onlyYourOwnDraftIsAskedAbout() async throws {
        var row = try draftRow()
        row.isYours = false
        workspace.source.list.queue = PRQueue([row])
        workspace.page.open(pr)
        await workspace.poll()
        #expect(ready.isDraft && ready.button == nil && ready.note == nil)
        #expect(!github.calls.contains(.read(OwnQueries.draftName)))
    }

    // Where the row starts with a step there's no icon for it.
    @Test func aDraftSaysSoWhereThereIsNoIcon() throws {
        var row = try draftRow()
        func why() -> String {
            QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt).why
        }
        expectEqual(why(), "Checks failed")
        row.group = .needsAttention
        expectEqual(why(), "Draft \u{00b7} Checks failed")
        row.isDraft = false
        expectEqual(why(), "Checks failed")
    }
}
