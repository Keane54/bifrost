// The small changes of your own on FakeGitHub (docs/behaviour/reviews.md, "Small changes of your
// own"): Ready for review, and Edit and Delete of a comment you've sent. No test reaches GitHub, so
// they show what Bifrost does with an answer and not which one GitHub gives.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
private final class Fixture {
    let github = FakeGitHub()
    let lines = Recorder<String>()
    let log = TestLog()
    let polls = Recorder<Bool>()
    let turns = PRTurns()
    let pr: PRKey
    var time = Rows.now
    // GitHub: a draft, and one comment.
    var draft: [String: Any] = [
        "id": "PR_1", "state": "OPEN", "isDraft": true, "viewerCanUpdate": true,
        "reviewRequests": [
            "totalCount": 2,
            "nodes": [
                ["requestedReviewer": ["__typename": "User", "login": "user-b"]],
                ["requestedReviewer": ["__typename": "Team", "slug": "team-a"]],
            ],
        ],
    ]
    var comment: [String: Any]? = [
        "id": "C_1", "body": "Teh end", "state": "SUBMITTED", "viewerDidAuthor": true,
        "viewerCanUpdate": true, "viewerCanDelete": true,
    ]
    private(set) lazy var own = make()

    init() throws {
        pr = try Rows.key("Owner-A/Repo-A#7")
        github.live = { [unowned self] in answer($0.name) }
    }

    func answer(_ name: String) -> Data? {
        let data: [String: Any] =
            if name == OwnQueries.draftName {
                ["data": ["repository": ["pullRequest": draft]]]
            } else if let comment {
                ["data": ["nodes": [comment]]]
            } else {
                ["data": ["nodes": [NSNull()]], "errors": [["type": "NOT_FOUND"]]]
            }
        return try? JSONSerialization.data(withJSONObject: data)
    }

    func make(sends: Bool = true, on access: (any GitHubAccess)? = nil) -> OwnChanges {
        OwnChanges(
            sends: sends, github: GitHubClient(access: access ?? github), turns: turns,
            ended: { [polls] in polls.record(true) },
            eventLine: { [lines] in lines.record($0) }, log: log.writer,
            now: { [unowned self] in time })
    }

    func click(_ change: OwnChange) async -> OwnChangeResult? {
        await own.make(change, on: pr, click: UserClick())
        return own.results[OwnChanges.Place(pr, change.comment)]
    }

    // What GitHub does with each write, unless it never gets there.
    func takes(_ change: OwnChange) {
        switch change {
        case .ready: draft["isDraft"] = false
        case .edit(_, _, let text): comment?["body"] = text
        case .delete: comment = nil
        }
    }

    var writes: Int {
        github.calls.count { if case .write = $0 { true } else { false } }
    }

    // A good poll that long after now.
    func poll(_ seconds: Double) async {
        time = Rows.now.addingTimeInterval(seconds)
        await own.check()
    }
}

@MainActor
@Suite("the small changes of your own", .testTimeLimit)
struct OwnChangesTests {
    private let ready = OwnChange.ready(asked: ["user-b", "team-a"])

    private struct Case {
        var change: OwnChange
        var write: GitHubWrite
        var answer: String
        var read: String
    }

    private func cases() throws -> [Case] {
        let (pr, comment, click) = (try Rows.node("PR_1"), try Rows.node("C_1"), UserClick())
        return [
            Case(
                change: ready, write: .readyForReview(pr: pr, click: click),
                answer: """
                    {"data":{"markPullRequestReadyForReview":{"pullRequest":
                    {"id":"PR_1","isDraft":false}}}}
                    """, read: OwnQueries.draftName),
            Case(
                change: .edit(comment, from: "Teh end", to: "The end"),
                write: .editComment(comment, body: "The end", click: click),
                answer: """
                    {"data":{"updatePullRequestReviewComment":{"pullRequestReviewComment":
                    {"id":"C_1","body":"The end"}}}}
                    """, read: OwnQueries.commentsName),
            Case(
                change: .delete(comment, text: "Teh end"),
                write: .deleteComment(comment, click: click),
                answer: """
                    {"data":{"deletePullRequestReviewComment":{"clientMutationId":null}}}
                    """, read: OwnQueries.commentsName),
        ]
    }

    private func key(_ one: Case) -> String { FakeGitHub.key(one.write) }

    // One click, one look, one write.
    @Test func eachClickSendsOneWrite() async throws {
        for one in try cases() {
            let f = try Fixture()
            f.github.answers[key(one)] = .success(Data(one.answer.utf8))
            await expectEqual(f.click(one.change), .done(one.change))
            expectEqual(f.github.calls, [.read(one.read), .write(one.write)])
            #expect(f.lines.values.count == 1 && f.polls.values.count == 1)
            #expect(f.own.running.isEmpty && !f.turns.isTaken(f.pr))
            await f.poll(60)
            expectEqual(f.github.calls.count, 2)
        }
    }

    // GitHub took it and the answer got lost, or it says something else than it should.
    @Test func aLostAnswerIsLookedUpAndNeverSentAgain() async throws {
        let answers: [Result<Data, GitHubError>] = [
            .failure(.timedOut), .success(Data("{}".utf8)),
        ]
        for one in try cases() {
            for answer in answers {
                let f = try Fixture()
                f.github.answers[key(one)] = answer
                f.github.onWrite = { _ in f.takes(one.change) }
                await expectEqual(f.click(one.change), .done(one.change))
                #expect(f.writes == 1 && f.lines.values.count == 1 && f.log.records.isEmpty)
            }
        }
    }

    // It never got there. Clicks only look until half a minute has passed, and the next one after
    // that is a new one.
    @Test func whatDidNotArriveCanBeSentAgainByAClickOnly() async throws {
        for one in try cases() {
            let f = try Fixture()
            let place = OwnChanges.Place(f.pr, one.change.comment)
            f.github.answers[key(one)] = .failure(.timedOut)
            await expectEqual(f.click(one.change), .notConfirmed)
            await expectEqual(f.click(one.change), .notConfirmed)
            await f.poll(10)
            #expect(f.writes == 1 && f.own.isInDoubt(place))
            await f.poll(Submission.settleTime)
            #expect(f.own.results[place] == .notThere && !f.own.isInDoubt(place))
            await f.poll(120)
            expectEqual(f.writes, 1)
            #expect(f.log.records.count == 1 && f.log.problems.count == 1)
            expectEqual(f.log.records.first?.text.hasPrefix("Bifrost can't tell whether"), true)
            f.github.answers[key(one)] = .success(Data(one.answer.utf8))
            await expectEqual(f.click(one.change), .done(one.change))
            #expect(f.writes == 2 && f.log.problems.isEmpty)
        }
    }

    @Test func aRefusalIsNotInDoubt() async throws {
        for one in try cases() {
            let f = try Fixture()
            f.github.answers[key(one)] = .failure(.refused("No"))
            await expectEqual(f.click(one.change), .failed(.refused("No")))
            #expect(!f.own.isInDoubt(OwnChanges.Place(f.pr, one.change.comment)))
            #expect(f.lines.values.isEmpty)
            expectEqual(f.log.records.map(\.detail), ["No"])
            expectEqual(f.log.records.first?.text.hasPrefix("GitHub didn't take "), true)
        }
    }

    // It's there already, for example by a click from before a restart.
    @Test func whatIsThereAlreadyIsDoneWithoutAWrite() async throws {
        for one in try cases() {
            let f = try Fixture()
            f.takes(one.change)
            await expectEqual(f.click(one.change), .done(one.change))
            expectEqual(f.writes, 0)
        }
    }

    @Test func aCommentThatChangedOrWentSendsNothing() async throws {
        let id = try Rows.node("C_1")
        let edit = OwnChange.edit(id, from: "Teh end", to: "The end")
        let f = try Fixture()
        f.comment?["body"] = "Teh end\r\n"
        f.comment?["viewerCanUpdate"] = false
        await expectEqual(f.click(edit), .notAllowed)
        f.comment?["body"] = "Somebody else's words"
        await expectEqual(f.click(edit), .changed("Somebody else's words"))
        await expectEqual(f.click(.delete(id, text: "Teh end")), .changed("Somebody else's words"))
        f.comment = nil
        await expectEqual(f.click(edit), .gone)
        f.github.answers[OwnQueries.commentsName] = .failure(.timedOut)
        await expectEqual(f.click(edit), .failed(.timedOut))
        expectEqual(f.writes, 0)
        expectEqual(
            f.log.records.map(\.text), ["Bifrost couldn't read Owner-A/Repo-A#7 on GitHub."])
    }

    @Test func aPullRequestThatIsClosedOrNotYoursToChangeStays() async throws {
        let f = try Fixture()
        f.draft["viewerCanUpdate"] = false
        await expectEqual(f.click(ready), .notAllowed)
        f.draft["state"] = "MERGED"
        await expectEqual(f.click(ready), .notOpen(.merged))
        expectEqual(f.writes, 0)
    }

    // The click is for the people who were on the screen, in whatever order GitHub has them.
    @Test func readyAsksNobodyWhoWasNotOnTheScreen() async throws {
        let f = try Fixture()
        for shown in [["user-b"], [], nil] as [[String]?] {
            let result = await f.click(.ready(asked: shown))
            expectEqual(result, .asksOthers(["user-b", "team-a"]))
        }
        #expect(f.writes == 0 && f.polls.values.isEmpty)
        f.github.answers["markPullRequestReadyForReview"] = .failure(.timedOut)
        await expectEqual(f.click(.ready(asked: ["team-a", "user-b"])), .notConfirmed)
        // Somebody else is asked while it's in doubt. That doesn't settle it.
        f.draft["reviewRequests"] = ["totalCount": 0, "nodes": []]
        await expectEqual(f.click(.ready(asked: [])), .notConfirmed)
        #expect(f.writes == 1 && f.own.isInDoubt(OwnChanges.Place(f.pr)))
    }

    @Test func anythingElseThatWritesThereGoesFirst() async throws {
        let f = try Fixture()
        await f.turns.take(f.pr)
        await expectEqual(f.click(ready), .busy)
        #expect(f.github.calls.isEmpty)
    }

    @Test func switchedOffNothingIsEvenRead() async throws {
        for one in try cases() {
            let f = try Fixture()
            let off = f.make(sends: false)
            await off.make(one.change, on: f.pr, click: UserClick())
            expectEqual(off.results[OwnChanges.Place(f.pr, one.change.comment)], .switchedOff)
            #expect(f.github.calls.isEmpty)
        }
    }

    // Bifrost Inside reads what it needs, and each write is stopped before gh starts.
    @Test func bifrostInsideRefusesEachOfThem() async throws {
        for one in try cases() {
            let f = try Fixture()
            let answer = String(decoding: try #require(f.answer(one.read)), as: UTF8.self)
            let base = FakeRunner(ExecResult(.exited(0), stdout: answer))
            let folder = URL(filePath: "/nonexistent-bifrost-test/reviews")
            let inside = f.make(
                on: GHRunner(
                    gh: GHCommand(
                        path: "gh", environment: [:], folder: folder,
                        runner: ReadOnlyRunner(base, in: folder, refused: { _, _ in }))))
            let place = OwnChanges.Place(f.pr, one.change.comment)
            await inside.make(one.change, on: f.pr, click: UserClick())
            #expect(inside.results[place] == .failed(.readOnly) && !inside.isInDoubt(place))
            expectEqual(base.commands.count, 1)
            let sent = String(decoding: try #require(base.commands.first?.input), as: UTF8.self)
            #expect(sent.contains("query Own") && !sent.contains("mutation"))
        }
    }

    // MARK: - The reads

    @Test func whoIsAskedIsOnlySaidWhenGitHubToldAll() async throws {
        let f = try Fixture()
        try await expectEqual(f.own.draft(f.pr).asked, ["user-b", "team-a"])
        f.draft["reviewRequests"] = ["totalCount": 101, "nodes": []]
        #expect(try await f.own.draft(f.pr).asked == nil)
        f.draft["reviewRequests"] = [
            "totalCount": 1, "nodes": [["requestedReviewer": NSNull()]],
        ]
        #expect(try await f.own.draft(f.pr).asked == nil)
        f.draft["isDraft"] = nil
        await #expect(throws: GitHubError.badAnswer) { try await f.own.draft(f.pr) }
    }

    @Test func onlyYourOwnSentCommentsCanBeChanged() async throws {
        let f = try Fixture()
        let id = try Rows.node("C_1")
        try await expectEqual(f.own.comments([id])[id], SentComment(id: id, body: "Teh end"))
        for (field, value) in [("state", "PENDING"), ("viewerDidAuthor", false)] as [(String, Any)]
        {
            let g = try Fixture()
            g.comment?[field] = value
            let now = try #require(try await g.own.comments([id])[id])
            #expect(!now.canEdit && !now.canDelete, "\(field)")
        }
        f.comment = nil
        #expect(try await f.own.comments([id]).isEmpty)
        // It's only gone when GitHub says so.
        f.github.answers[OwnQueries.commentsName] = .success(
            Data(#"{"data":{"nodes":[null]},"errors":[{"type":"FORBIDDEN"}]}"#.utf8))
        await #expect(throws: GitHubError.badAnswer) { try await f.own.comments([id]) }
        let many = try (0..<150).map { try Rows.node("C_\($0)") }
        f.github.answers = [:]
        let before = f.github.calls.count
        #expect(try await f.own.comments(many).isEmpty)
        expectEqual(f.github.calls.count, before + 2)
    }
}
