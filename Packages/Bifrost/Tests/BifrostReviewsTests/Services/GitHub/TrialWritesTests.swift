// What the trial build may write (docs/behaviour/shell.md, "The trial build"). The runner behind
// the filter is a fake that gives GitHub's answer and keeps each command it gets. Every kind of
// write goes through it with the fake gh in GitHubWriteTests.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

private let home = URL(filePath: "/nonexistent-bifrost-test/trial", directoryHint: .isDirectory)
private let own = "/nonexistent-bifrost-test/trial/.bifrost/reviews"

// GitHub's answer to whose ID it is. The way it is here, a write may go.
struct TrialAnswer {
    var type = "PullRequest"
    var fields: [String: JSONValue] = [
        "number": 7, "repository": ["nameWithOwner": "Owner-A/Repo-A"],
    ]
    var isYours = true
    // Next to the data.
    var more: [String: JSONValue] = [:]

    var text: String {
        var node = type == "PullRequest" ? fields : ["pullRequest": .object(fields)]
        node["__typename"] = .string(type)
        if type == "PullRequestReviewComment" { node["viewerDidAuthor"] = .bool(isYours) }
        let answer = more.merging(["data": ["node": .object(node)]]) { given, _ in given }
        return String(decoding: GitHubJSON.encode(.object(answer)), as: UTF8.self)
    }

    func with(_ field: String, _ value: JSONValue?) -> TrialAnswer {
        var answer = self
        answer.fields[field] = value
        return answer
    }
}

private func trial() throws -> TrialWrites {
    TrialWrites(try #require(PRKey(text: "Owner-A/Repo-A#7")))
}

private func ready() throws -> GitHubWrite {
    .readyForReview(pr: try #require(NodeID("PR_1")), click: UserClick())
}

private func edit() throws -> GitHubWrite {
    .editComment(try #require(NodeID("PRRC_1")), body: "Other words.", click: UserClick())
}

private func command(_ input: Data, in folder: String? = own) -> Command {
    Command("gh", GitHubQuery.arguments, directory: folder, timeout: .seconds(1), input: input)
}

@Suite("what the trial build writes", .testTimeLimit)
struct TrialWritesTests {
    // How many commands ran for the write, and why it didn't go. Two are the read and the write.
    private func send(
        _ write: GitHubWrite, _ result: ExecResult
    ) async throws -> (runs: Int, why: String?) {
        let base = FakeRunner(result)
        let refused = Mutex<String?>(nil)
        let runner = ReadOnlyRunner(
            base, in: home, writes: try trial(),
            refused: { _, why in refused.withLock { $0 = why } })
        let answer = await runner.run(command(write.input))
        let why = refused.withLock { $0 }
        expectEqual((why == nil), answer.succeeded)
        let notSent = ExecResult(.notStarted, stderr: GitHubError.readOnlyRefusal)
        #expect(why == nil || answer == notSent)
        // The first is always the read, about the ID in the write.
        let asked = base.commands.first?.input.map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(asked.hasPrefix(#"{"query":"query TrialTarget("#) && asked.contains(#""id":"PR"#))
        if why == nil { expectEqual(base.commands.last, command(write.input)) }
        return (base.commands.count, why)
    }

    private func send(
        _ write: GitHubWrite, _ answer: TrialAnswer
    ) async throws -> (runs: Int, why: String?) {
        try await send(write, ExecResult(.exited(0), stdout: answer.text))
    }

    @Test func itGoesToThatPullRequest() async throws {
        #expect(try await send(ready(), TrialAnswer()) == (2, nil))
        // GitHub's names have no case.
        let small = TrialAnswer().with("repository", ["nameWithOwner": "owner-a/repo-a"])
        #expect(try await send(ready(), small) == (2, nil))
        #expect(try await send(edit(), TrialAnswer(type: "PullRequestReviewComment")) == (2, nil))
    }

    @Test func nothingGoesToAnythingElse() async throws {
        let right = TrialAnswer()
        for answer in [
            right.with("number", 8),
            right.with("repository", ["nameWithOwner": "Owner-A/Repo-B"]),
            right.with("repository", ["nameWithOwner": "Owner-B/Repo-A"]),
        ] {
            let sent = try await send(ready(), answer)
            expectEqual(sent.runs, 1)
            expectEqual(sent.why?.contains("for something else"), true, "\(answer.text)")
            // It goes in the system log.
            expectEqual(sent.why?.contains("Repo-A"), false)
            var comment = answer
            comment.type = "PullRequestReviewComment"
            try await expectEqual(send(edit(), comment).runs, 1, "\(comment.text)")
        }
        // The ID is something else than the write takes it for.
        let thread = TrialAnswer(type: "PullRequestReviewThread")
        for write in [try ready(), try edit()] {
            try await expectEqual(send(write, thread).runs, 1)
        }
        let others = TrialAnswer(type: "PullRequestReviewComment", isYours: false)
        try await expectEqual(send(edit(), others).why?.contains("isn't yours"), true)
    }

    @Test func nothingGoesWithoutAClearAnswer() async throws {
        let right = TrialAnswer()
        for field in right.fields.keys {
            try await expectEqual(send(ready(), right.with(field, nil)).runs, 1, "\(field)")
        }
        let results = [
            ExecResult(.exited(1), stdout: right.text), ExecResult(.timedOut, stdout: right.text),
            ExecResult(.exited(0)), ExecResult(.exited(0), stdout: "{}"),
            ExecResult(.exited(0), stdout: #"{"data":{"node":null}}"#),
            ExecResult(
                .exited(0), stdout: TrialAnswer(more: ["errors": [["message": "x"]]]).text),
        ]
        for result in results {
            let sent = try await send(ready(), result)
            #expect(sent.runs == 1 && sent.why?.contains("couldn't tell") == true, "\(result)")
        }
    }

    // These don't even get as far as the question.
    @Test func whatIsntOneOfItsWritesIsRefusedAtOnce() async throws {
        let base = FakeRunner(ExecResult(.exited(0), stdout: TrialAnswer().text))
        let runner = ReadOnlyRunner(base, in: home, writes: try trial(), refused: { _, _ in })
        let body = String(decoding: try ready().input, as: UTF8.self)
        for changed in [
            body + " ", body.replacing("markPull", with: "closePull"),
            body.replacing("{ pull", with: "{  pull"), body.replacing("PR_1", with: "PR 1"),
            body.replacing(#"{"query""#, with: #"{"operationName":"X","query""#),
            body.replacing(#""variables""#, with: #""variables":{"pr":"PR_2"},"variables""#),
        ] {
            #expect(changed != body)
            #expect(await !runner.run(command(Data(changed.utf8))).succeeded, "\(changed)")
        }
        #expect(await !runner.run(command(try ready().input, in: "/")).succeeded)
        #expect(await !runner.run(command(try ready().input, in: nil)).succeeded)
        for arguments in [
            ["pr", "merge", "7"], ["pr", "close", "7"], ["api", "--method", "POST", "repos/a/b"],
            GitHubQuery.arguments + ["-f", "x=y"],
        ] {
            var other = command(try ready().input)
            other.arguments = arguments
            #expect(await !runner.run(other).succeeded, "\(arguments)")
        }
        #expect(base.commands.isEmpty)
    }

    // Not even to a branch of its own pull request, as git doesn't say whose it is.
    @Test func itPushesNothing() async throws {
        let base = FakeRunner(ExecResult(.exited(0), stdout: TrialAnswer().text))
        let git = RepoGit(
            path: "git", environment: [:],
            layout: ReviewsLayout(folder: URL(filePath: own, directoryHint: .isDirectory)),
            runner: ReadOnlyRunner(base, in: home, writes: try trial(), refused: { _, _ in }))
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        for branch in ["feature/x", "main"] {
            let push = GitPush(commit: commit, branch: try #require(BranchName(branch)))
            let place = GitPlace.clone(try #require(RepoName("Owner-A/Repo-A")))
            #expect(await !git.run(.push(push), in: place).succeeded, "\(branch)")
        }
        #expect(base.commands.isEmpty)
    }
}
