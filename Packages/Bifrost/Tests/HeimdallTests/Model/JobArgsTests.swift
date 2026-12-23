import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation
import Testing

@testable import Heimdall

// What a module job sends the CLI and how its answer comes back. Each token is a fake made from a
// known start and repeated letters, so no test holds a real one.
private let token = "ghp_" + String(repeating: "A", count: 36)
private let secret = "s3cr3t-value-123"

// The CLI's JSON output around a result text.
private func output(_ result: String, isError: Bool = false) -> String {
    let fields: [String: WireValue] = [
        "type": .string("result"), "subtype": .string("success"), "is_error": .bool(isError),
        "result": .string(result), "session_id": .string("x"),
    ]
    let data = (try? JSONEncoder().encode(WireValue.object(fields))) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

@Suite("Job arguments")
struct JobArgsTests {
    @Test func theArgumentsAreExactlyThese() {
        let pinned = [
            "-p", "--safe-mode", "--no-session-persistence", "--disable-slash-commands",
            "--output-format", "json", "--tools", "", "--strict-mcp-config", "--mcp-config",
            #"{"mcpServers":{}}"#, "--setting-sources", "", "--settings",
            #"{"autoMemoryEnabled":false,"disableAllHooks":true,"#
                + #""disableSkillShellExecution":true,"includeGitInstructions":false,"#
                + #""permissions":{"deny":["Read(//**)"]}}"#,
            "--permission-mode", "dontAsk",
        ]
        #expect(JobArgs.arguments(model: .standard) == pinned)
        #expect(JobArgs.arguments(model: .opus) == pinned + ["--model", "opus"])
        #expect(JobArgs.arguments(model: .haiku) == pinned + ["--model", "haiku"])
    }

    // An @path in a module's text would have the CLI attach that file, and the job's folder would
    // give it git details, so jobs turn both off.
    @Test func theEnvironmentTurnsFileMentionsAndGitOff() {
        #expect(
            SealedRun.environment == [
                "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1",
                "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS": "1",
            ])
    }

    // Both decodes would recurse once a level, so a deep answer is turned down before either.
    @Test func aDeepAnswerIsRefusedBeforeItsDecoded() {
        let deep = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)
        #expect(
            JobArgs.answer(stdout: output(deep), json: true, secrets: [])
                == .failure(.jobNotJSON))
        let deepOutput = #"{"type":"result","is_error":false,"result":"hi","x":"#
            + deep + "}"
        #expect(
            JobArgs.answer(stdout: deepOutput, json: false, secrets: []) == .failure(.jobFailed))
        #expect(JobArgs.errorText(stdout: deepOutput) == nil)
        // A text job doesn't decode its answer, so the brackets come back as text.
        #expect(
            JobArgs.answer(stdout: output(deep), json: false, secrets: [])
                == .success(.object(["text": .string(deep)])))
    }

    @Test func theTextPutsTheHeaderFirstAndTheInputInItsBlock() {
        let both = JobRequest(prompt: "Sort these.", input: "pear\napple", json: false)
        #expect(
            JobArgs.text(both, secrets: [])
                == "This is a Bifrost module job.\n\nSort these.\n\n<input>\npear\napple\n</input>")
        let promptOnly = JobRequest(prompt: "Say hi.", input: "", json: false)
        #expect(JobArgs.text(promptOnly, secrets: []) == "This is a Bifrost module job.\n\nSay hi.")
        let json = JobRequest(prompt: "List them.", input: "a", json: true)
        #expect(
            JobArgs.text(json, secrets: [])
                == "This is a Bifrost module job.\n\nList them.\n\n<input>\na\n</input>\n\n"
                + "Answer with only one JSON value and no other text.")
    }

    @Test func theTextIsFiltered() {
        let request = JobRequest(
            prompt: "Use \(token) here", input: "and \(token) with \(secret)", json: false)
        let text = JobArgs.text(request, secrets: [secret])
        #expect(
            text == "This is a Bifrost module job.\n\nUse *** here\n\n<input>\nand *** with ***\n"
                + "</input>")
        #expect(!text.contains("ghp_"))
    }

    @Test func anAnswerIsTextOrJSON() {
        let plain = #"{"type":"result","is_error":false,"result":"hi"}"#
        #expect(
            JobArgs.answer(stdout: plain, json: false, secrets: [])
                == .success(.object(["text": .string("hi")])))
        #expect(
            JobArgs.answer(stdout: output("[1,2]"), json: true, secrets: [])
                == .success(.object(["json": .array([.number(1), .number(2)])])))
        #expect(
            JobArgs.answer(stdout: output(#" "just a string" "#), json: true, secrets: [])
                == .success(.object(["json": .string("just a string")])))
        // A text job keeps the answer as it came, JSON or not.
        #expect(
            JobArgs.answer(stdout: output("[1,2]\n"), json: false, secrets: [])
                == .success(.object(["text": .string("[1,2]\n")])))
    }

    @Test func aFencedJSONAnswerParses() {
        #expect(
            JobArgs.answer(stdout: output("```json\n{\"a\": 1}\n```"), json: true, secrets: [])
                == .success(.object(["json": .object(["a": .number(1)])])))
        #expect(
            JobArgs.answer(stdout: output("\n```\n[true]\n```\n"), json: true, secrets: [])
                == .success(.object(["json": .array([.bool(true)])])))
    }

    @Test func anAnswerThatIsntJSONIsRefused() {
        for result in ["Sure, [1,2]", "[1,2] and more", "", "```json\n{\"a\":\n```", "[1] [2]"] {
            #expect(
                JobArgs.answer(stdout: output(result), json: true, secrets: [])
                    == .failure(.jobNotJSON), "\(result)")
        }
    }

    @Test func anErrorResultIsJobFailed() {
        let failures = [
            output("Credit balance is too low", isError: true),
            #"{"type":"result","result":"hi"}"#,
            #"{"type":"result","is_error":false}"#,
            #"{"type":"result","is_error":false,"result":7}"#,
            #"{"type":"assistant","is_error":false,"result":"hi"}"#,
            #"[{"type":"result","is_error":false,"result":"hi"}]"#,
            "not json at all",
            "",
        ]
        for stdout in failures {
            #expect(
                JobArgs.answer(stdout: stdout, json: false, secrets: []) == .failure(.jobFailed),
                "\(stdout)")
            #expect(
                JobArgs.answer(stdout: stdout, json: true, secrets: []) == .failure(.jobFailed),
                "\(stdout)")
        }
    }

    @Test func theResultIsFiltered() {
        #expect(
            JobArgs.answer(stdout: output("it was \(token)"), json: false, secrets: [])
                == .success(.object(["text": .string("it was ***")])))
        let json = #"{"\#(token)": ["\#(secret)", "keep"]}"#
        let masked = WireValue.object(["***": .array([.string("***"), .string("keep")])])
        #expect(
            JobArgs.answer(stdout: output(json), json: true, secrets: [secret])
                == .success(.object(["json": masked])))
    }
}
