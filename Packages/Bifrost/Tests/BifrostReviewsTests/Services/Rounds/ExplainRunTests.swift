// A run of Explain with a made-up CLI: what it's given, and which answers get through. Nothing is
// started, and that a cancel or the time limit reaches a real process is in JobRunTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// What a real sealed run of 2.1.357 says, with two of its seven built-in plugins.
private let start =
    #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[],"model":"x","plugins":["#
    + #"{"name":"cc-plugin-privacy","path":"builtin","source":"cc-plugin-privacy@builtin"},"#
    + #"{"name":"cc-plugin-flag","path":"builtin","source":"cc-plugin-flag@builtin"}]}"#
private let answer = #"{"type":"result","subtype":"success","is_error":false,"result":"It adds."}"#

private func started(
    tools: String = "[]", servers: String = "[]", plugins: String = "[]"
) -> String {
    #"{"type":"system","subtype":"init","tools":\#(tools),"mcp_servers":\#(servers),"#
        + #""plugins":\#(plugins)}"#
}

private final class MadeUpCLI: CommandRunner {
    let commands = Recorder<Command>()
    let version: String
    let result: ExecResult

    init(_ result: ExecResult, version: String = "2.1.318") {
        self.version = version
        self.result = result
    }

    convenience init(_ lines: String...) {
        self.init(ExecResult(.exited(0), stdout: lines.joined(separator: "\n") + "\n"))
    }

    func run(_ command: Command) async -> ExecResult {
        if command.arguments == ["--version"] {
            return ExecResult(.exited(0), stdout: "\(version) (Claude Code)\n")
        }
        commands.record(command)
        return result
    }
}

@Suite("A run of Explain", .testTimeLimit)
struct ExplainRunTests {
    private let request: ExplainRequest
    private let version: ClaudeCodeVersion = "2.1.318"

    init() throws {
        request = try ExplainRequest(
            FindingPlace(path: "a.swift", line: 1, side: .right),
            in: #require(FileDiff(old: ["a + b"], new: ["a + b"], changes: [])))
    }

    private func explain(
        _ cli: MadeUpCLI, model: ModelChoice = .standard, refused: String? = nil,
        after log: TestLog? = nil
    ) async throws -> (outcome: ExplainOutcome, log: [LogRecord]) {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        // A link where its folder goes, to one with something in it, which has to stay.
        let kept = temp.appending("kept")
        try FileManager.default.createDirectory(
            atPath: kept + "/file", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: temp.appending("explain"), withDestinationPath: kept)
        defer { #expect(fileExists(kept + "/file") && !fileExists(temp.appending("explain/file"))) }
        let log = if let log { log } else { await TestLog() }
        let run = ExplainRun(
            claude: ClaudeRunner(path: "/fake/claude", baseEnvironment: [:], runner: cli),
            folder: temp.url.appending(path: "explain", directoryHint: .isDirectory),
            log: await log.writer)
        let outcome = await run.run(request, model: model, refused: refused)
        return (outcome, await log.problems)
    }

    @Test func theTextGoesToASealedRun() async throws {
        let cli = MadeUpCLI(start, #"{"type":"assistant","message":{}}"#, answer)
        let (outcome, log) = try await explain(cli, model: .opus)
        #expect(outcome == .answer("It adds.") && log.isEmpty)
        let command = try #require(cli.commands.values.first)
        expectEqual(command.arguments, SealedRun.arguments(model: .opus))
        expectEqual(command.input, Data(request.text.utf8))
        expectEqual(command.environment?["CLAUDE_CODE_DISABLE_FILE_MENTIONS"], "1")
        expectEqual(command.environment?["CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS"], "1")
        expectEqual(command.directory?.hasSuffix("/explain"), true)
        #expect(command.ownsGroup && command.waitsForEnd && command.timeout == ExplainRun.limit)
        #expect(command.priority == .userInitiated && command.outputLimit == 1_048_576)
    }

    // Something it started with, a list that isn't there and no first event at all count the same.
    @Test func anythingButASealedStartThrowsTheAnswerAway() async throws {
        let cases = [
            (started(tools: #"["Bash","Read"]"#), "started with tools: Bash, Read."),
            (
                started(tools: #"["1","2","3","4","5","6"]"#),
                "started with tools: 1, 2, 3, 4, 5 and 1 more."
            ),
            (
                started(servers: #"[{"name":"board","status":"connected"}]"#, plugins: #"[{}]"#),
                "started with servers: board; plugins: ?."
            ),
            (
                #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}"#,
                "started with plugins unknown."
            ),
            (start + "\n" + started(tools: #"["Bash"]"#), "started with tools: Bash."),
            (
                started(
                    plugins: #"[{"name":"a","source":"a@builtin"},{"name":"b","source":"b@team"},"#
                        + #"{"name":"c","source":"a@builtin"},{"name":"d"}]"#),
                "started with plugins: b, c, d."
            ),
            (#"{"type":"assistant","message":{}}"#, "didn't say what it started with."),
        ]
        for (first, line) in cases {
            let (outcome, log) = try await explain(MadeUpCLI(first, answer))
            expectEqual(outcome, .notSealed(version), "\(first)")
            expectEqual(log.map(\.text), ["Explain is off until you update Claude Code."])
            expectEqual(log.map(\.detail), ["Version 2.1.318 " + line])
            expectEqual(log.map(\.severity), [.warning])
        }
        // A run that failed in the end is no better when it had a tool.
        let failed = ExecResult(.timedOut, stdout: started(tools: #"["Bash"]"#) + "\n")
        try await expectEqual(explain(MadeUpCLI(failed)).outcome, .notSealed(version))
    }

    @Test func nothingIsSentToAVersionThatWasRefusedOrIsTooOld() async throws {
        let refused = MadeUpCLI(start, answer)
        let (outcome, _) = try await explain(refused, refused: "2.1.318")
        #expect(outcome == .failed(ExplainRun.unsafeText) && refused.commands.values.isEmpty)
        let next = MadeUpCLI(start, answer)
        try await expectEqual(explain(next, refused: "2.1.317").outcome, .answer("It adds."))

        let old = MadeUpCLI(ExecResult(.exited(0)), version: "2.1.298")
        let (needsNewer, log) = try await explain(old)
        expectEqual(needsNewer, .failed("Update Claude Code to 2.1.299 or later to use Explain."))
        expectEqual(log.map(\.why), ["This Mac has Claude Code 2.1.298."])
        expectEqual(log.map(\.next), ["Update Claude Code to 2.1.299 or later to use Explain."])
        let unknown = MadeUpCLI(ExecResult(.exited(0)), version: "new")
        try await expectEqual(
            explain(unknown).outcome,
            .failed("Couldn\u{2019}t check the Claude Code version."))
        #expect(old.commands.values.isEmpty && unknown.commands.values.isEmpty)
    }

    // An ordinary failure, such as no network, leaves Explain on.
    @Test func aFailureSaysWhy() async throws {
        let token = "ghp_" + String(repeating: "A", count: 36)
        let error = #"{"type":"result","is_error":true,"result":"No network \#(token)\nmore"}"#
        let plain = "The agent couldn\u{2019}t explain this."
        let ended = "The agent ended with an error."
        let cases: [(ExecResult, String, String, String?)] = [
            (
                ExecResult(.exited(1), stdout: start + "\n" + error),
                "The agent said: No network ***", ended, "No network ***"
            ),
            (
                ExecResult(.exited(1), stderr: "unknown option\nusage"), plain, ended,
                "unknown option"
            ),
            (ExecResult(.exited(0), stdout: start), plain, ended, nil),
            (
                ExecResult(.timedOut, stdout: start), "The agent took too long.",
                "The agent took too long.", nil
            ),
            (
                ExecResult(
                    .exited(0),
                    stdout: start + "\n" + #"{"type":"result","is_error":false,"result":" "}"#),
                "The agent gave no answer.", "The agent gave no answer.", nil
            ),
        ]
        for (result, words, why, detail) in cases {
            let (outcome, log) = try await explain(MadeUpCLI(result))
            expectEqual(outcome, .failed(words))
            let row = try #require(log.first)
            #expect(row.text == "Bifrost couldn't get an explanation." && row.why == why)
            #expect(row.detail == detail && row.fault == .agent && log.count == 1)
        }
        let stopped = try await explain(MadeUpCLI(ExecResult(.cancelled, stdout: start)))
        #expect(stopped.outcome == .stopped && stopped.log.isEmpty)

        let log = await TestLog()
        _ = try await explain(MadeUpCLI(ExecResult(.timedOut, stdout: start)), after: log)
        await expectEqual(log.problems.count, 1)
        #expect(try await explain(MadeUpCLI(start, answer), after: log).log.isEmpty)
    }
}
