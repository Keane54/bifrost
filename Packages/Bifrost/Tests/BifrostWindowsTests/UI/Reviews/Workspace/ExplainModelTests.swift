// The card of Explain, apart from how it looks (ExplainModel). What a run makes of its output is in
// ExplainRunTests.
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// Starts with the tools it's given and answers at once, or runs until it's cancelled.
final class MadeUpCLI: CommandRunner {
    let runs = Recorder<String>()
    // Every start, also the one that asks for the version.
    let starts = Recorder<[String]>()
    let tools: String
    let waits: Bool
    let answer: String

    init(tools: String = "[]", waits: Bool = false, answer: String = "It adds.") {
        self.tools = tools
        self.answer = answer
        self.waits = waits
    }

    func run(_ command: Command) async -> ExecResult {
        starts.record(command.arguments)
        if command.arguments == ["--version"] {
            return ExecResult(.exited(0), stdout: "2.1.318 (Claude Code)\n")
        }
        runs.record(String(decoding: command.input ?? Data(), as: UTF8.self))
        if waits {
            try? await Task.sleep(for: .seconds(3600))
            return ExecResult(.cancelled)
        }
        let answer = (try? JSONEncoder().encode(answer)).map { String(decoding: $0, as: UTF8.self) }
        return ExecResult(
            .exited(0),
            stdout: #"{"type":"system","subtype":"init","tools":\#(tools),"mcp_servers":[],"#
                + #""plugins":[]}"# + "\n"
                + #"{"type":"result","is_error":false,"result":\#(answer ?? "")}"# + "\n")
    }
}

@MainActor
@Suite("The card of Explain", .testTimeLimit)
struct ExplainModelTests {
    private let folder: TemporaryFolder
    private let kept = Recorder<ExplainChoices>()
    private let place = FindingPlace(path: "a.swift", line: 2, side: .right, startLine: 1)
    private let diff: FileDiff
    private let seen: ExplainModel.Seen
    private let request: ExplainRequest
    private let repo: RepoName
    private let other: RepoName

    init() throws {
        folder = try TemporaryFolder()
        diff = try #require(FileDiff(old: ["a", "b"], new: ["a", "b"], changes: []))
        request = try ExplainRequest(place, in: diff)
        seen = ExplainModel.Seen(
            bases: Workspace.comparison(try Workspace.facts(try Workspace.key(1)), files: 1).bases,
            scope: .all, isSinceViewed: false)
        repo = try #require(RepoName("owner-a/repo-a"))
        other = try #require(RepoName("owner-a/repo-b"))
    }

    private func model(
        _ cli: (any CommandRunner)?, choices: ExplainChoices = ExplainChoices(), isOn: Bool = true
    ) -> ExplainModel {
        self.model(cli, store: ExplainStore(choices, keep: { [kept] in kept.record($0) }), isOn)
    }

    private func model(
        _ cli: (any CommandRunner)?, store: ExplainStore, _ isOn: Bool = true
    ) -> ExplainModel {
        let folder = folder
        return ExplainModel(
            store: store, isOn: isOn,
            run: {
                cli.map {
                    let claude = ClaudeRunner(path: "/fake", baseEnvironment: [:], runner: $0)
                    return ExplainRun(
                        claude: claude,
                        folder: folder.url.appending(path: "explain"), log: .none)
                }
            }, model: { .standard })
    }

    private func explain(_ model: ExplainModel, _ repo: RepoName) {
        model.explain(place, in: diff, seen: seen, repo: repo)
    }

    // Nothing goes out before you've seen the text, and Always is for that one repository.
    @Test func theFirstTimeInARepositoryAsks() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI()
        let model = model(cli)
        explain(model, repo)
        #expect(model.card?.state == .asking && model.running == nil)
        expectEqual(model.card?.words, "Share this with Claude Code?")
        model.tick(always: true)
        model.send()
        expectEqual(model.card?.state, .explaining)
        expectEqual(model.card?.words, "Explaining 2 lines…")
        await ended(model.running)
        expectEqual(model.card?.state, .answer("It adds."))
        expectEqual(cli.runs.values, [request.text])
        expectEqual(kept.values.map(\.always), [[repo]])

        // The same lines again don't use the plan again, and after Close they do.
        explain(model, repo)
        #expect(model.card?.state == .answer("It adds.") && cli.runs.values.count == 1)
        model.close()
        explain(model, repo)
        expectEqual(model.card?.state, .explaining)
        await ended(model.running)
        explain(model, other)
        expectEqual(model.card?.state, .asking)
        model.close()
        #expect(model.card == nil && cli.runs.values.count == 2 && kept.values.count == 1)
    }

    // Always is for one owner's repository, so a fork and one of the same name ask, and so does
    // that repository once Settings has taken it back. Before the yes not even the version is asked
    // for.
    @Test func alwaysIsForOneRepositoryUntilItsTakenBack() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI()
        var choices = ExplainChoices()
        choices.always = [repo]
        let store = ExplainStore(choices)
        let model = model(cli, store: store)
        for other in ["owner-b/repo-a", "owner-a/repo-a-fork"] {
            explain(model, try #require(RepoName(other)))
            expectEqual(model.card?.state, .asking)
        }
        store.choices.always.remove(repo)
        explain(model, repo)
        #expect(model.card?.state == .asking && model.running == nil && cli.starts.values.isEmpty)
        // A tick you don't send with counts for nothing.
        model.tick(always: true)
        model.close()
        #expect(store.choices.always.isEmpty && cli.starts.values.isEmpty)
    }

    // Each way it can go wrong says so and keeps the lines, and Try again sends the same text.
    @Test func afterAFailureTheSameLinesGoAgain() async throws {
        defer { folder.remove() }
        let start = #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[],"plugins":[]}"#
        func failed(_ says: String) -> ExecResult {
            ExecResult(
                .exited(1),
                stdout: start + "\n" + #"{"type":"result","is_error":true,"result":"\#(says)"}"#)
        }
        let cases: [(ExecResult, String)] = [
            (failed("Connection error."), "The agent said: Connection error."),
            (failed("Not logged in"), "The agent said: Not logged in"),
            (failed("You've hit your limit"), "The agent said: You've hit your limit"),
            (
                ExecResult(.exited(0), stdout: start + "\n" + #"{"type":"result","is_err"#),
                "The agent couldn\u{2019}t explain this."
            ),
            (ExecResult(.timedOut, stdout: start), "The agent took too long."),
        ]
        for (result, words) in cases {
            let texts = Recorder<String>()
            let model = model(
                FakeRunner { command in
                    if command.arguments == ["--version"] {
                        return ExecResult(.exited(0), stdout: "2.1.318 (Claude Code)\n")
                    }
                    texts.record(String(decoding: command.input ?? Data(), as: UTF8.self))
                    if texts.values.count == 1 { return result }
                    let answer = #"{"type":"result","is_error":false,"result":"It adds."}"#
                    return ExecResult(.exited(0), stdout: start + "\n" + answer)
                })
            explain(model, repo)
            model.send()
            await ended(model.running)
            #expect(model.card?.state == .failed(words) && model.card?.place == place)
            model.send()
            await ended(model.running)
            expectEqual(model.card?.state, .answer("It adds."))
            expectEqual(texts.values, [request.text, request.text])
        }
    }

    @Test func aStoppedOrClosedOneNeverComesBack() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI(waits: true)
        let model = model(cli)
        explain(model, repo)
        model.send()
        try #require(await waitUntil { cli.runs.values.count == 1 })
        model.stop()
        expectEqual(model.card?.state, .stopped)
        await ended(model.running)
        expectEqual(model.card?.state, .stopped)

        model.send()
        expectEqual(model.card?.state, .explaining)
        try #require(await waitUntil { cli.runs.values.count == 2 })
        model.close()
        await ended(model.running)
        #expect(model.card == nil && kept.values.isEmpty)
    }

    @Test func tooMuchSaysSoAndSendsNothing() throws {
        defer { folder.remove() }
        let cli = MadeUpCLI()
        var choices = ExplainChoices()
        choices.always = [repo]
        let model = model(cli, choices: choices)
        let lines = (0...ExplainRequest.maxLines).map { "let a\($0) = 0" }
        let place = FindingPlace(path: "a.swift", line: lines.count, side: .right, startLine: 1)
        let long = try #require(FileDiff(old: lines, new: lines, changes: []))
        model.explain(place, in: long, seen: seen, repo: repo)
        let why = ExplainRequest.Refusal.tooManyLines.message
        #expect(model.card?.words == why && model.card?.request == nil)
        model.send()
        #expect(model.card?.words == why && model.running == nil && cli.runs.values.isEmpty)
    }

    // The version is kept, so a restart doesn't send anything to it either.
    @Test func aRunThatWasntSealedTurnsItOff() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI(tools: #"["Bash"]"#)
        let first = model(cli)
        explain(first, repo)
        first.tick(always: true)
        first.send()
        await ended(first.running)
        expectEqual(first.card?.state, .failed(ExplainRun.unsafeText))
        let saved = try #require(kept.values.last)
        expectEqual(saved.refused, "2.1.318")

        let data = try JSONEncoder().encode(saved)
        let again = model(cli, choices: try JSONDecoder().decode(ExplainChoices.self, from: data))
        explain(again, repo)
        await ended(again.running)
        #expect(again.card?.state == .failed(ExplainRun.unsafeText) && cli.runs.values.count == 1)
    }

    @Test func itIsOnInTheAppAndNotWithoutAnAgent() {
        defer { folder.remove() }
        #expect(ExplainModel.isOn)
        for model in [model(nil), model(MadeUpCLI(), isOn: false)] {
            explain(model, repo)
            #expect(!model.isOffered && model.card == nil)
        }
    }
}
