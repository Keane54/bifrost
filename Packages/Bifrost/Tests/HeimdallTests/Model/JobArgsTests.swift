import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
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

// The answer of a job whose CLI printed this, read as a job's run reads it.
private func answer(
    stdout: String, json: Bool, secrets: [String]
) -> Result<WireValue, CallRefusal> {
    JobArgs.answer(
        SealedOutput(stdout, reads: JobArgs.isShallow).reply, json: json, secrets: secrets)
}

@Suite("Job arguments")
struct JobArgsTests {
    // Both decodes would recurse once a level, so a deep answer is turned down before either.
    @Test func aDeepAnswerIsRefusedBeforeItsDecoded() {
        let deep = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)
        expectEqual(
            answer(stdout: output(deep), json: true, secrets: []),
            .failure(.jobNotJSON))
        let deepOutput = #"{"type":"result","is_error":false,"result":"hi","x":"#
            + deep + "}"
        expectEqual(
            answer(stdout: deepOutput, json: false, secrets: []), .failure(.jobFailed))
        // A text job doesn't decode its answer, so the brackets come back as text.
        expectEqual(
            answer(stdout: output(deep), json: false, secrets: []),
            .success(.object(["text": .string(deep)])))
    }

    @Test func theTextPutsTheHeaderFirstAndTheInputInItsBlock() {
        let both = JobRequest(prompt: "Sort these.", input: "pear\napple", json: false)
        expectEqual(
            JobArgs.text(both, secrets: []),
            "This is a Bifrost module job.\n\nSort these.\n\n<input>\npear\napple\n</input>")
        let promptOnly = JobRequest(prompt: "Say hi.", input: "", json: false)
        expectEqual(
            JobArgs.text(promptOnly, secrets: []), "This is a Bifrost module job.\n\nSay hi.")
        let json = JobRequest(prompt: "List them.", input: "a", json: true)
        expectEqual(
            JobArgs.text(json, secrets: []),
            "This is a Bifrost module job.\n\nList them.\n\n<input>\na\n</input>\n\n"
                + "Answer with only one JSON value and no other text.")
    }

    @Test func theTextIsFiltered() {
        let request = JobRequest(
            prompt: "Use \(token) here", input: "and \(token) with \(secret)", json: false)
        let text = JobArgs.text(request, secrets: [secret])
        expectEqual(
            text,
            "This is a Bifrost module job.\n\nUse *** here\n\n<input>\nand *** with ***\n"
                + "</input>")
        #expect(!text.contains("ghp_"))
    }

    @Test func anAnswerIsTextOrJSON() {
        let plain = #"{"type":"result","is_error":false,"result":"hi"}"#
        expectEqual(
            answer(stdout: plain, json: false, secrets: []),
            .success(.object(["text": .string("hi")])))
        expectEqual(
            answer(stdout: output("[1,2]"), json: true, secrets: []),
            .success(.object(["json": .array([.number(1), .number(2)])])))
        expectEqual(
            answer(stdout: output(#" "just a string" "#), json: true, secrets: []),
            .success(.object(["json": .string("just a string")])))
        // A text job keeps the answer as it came, JSON or not.
        expectEqual(
            answer(stdout: output("[1,2]\n"), json: false, secrets: []),
            .success(.object(["text": .string("[1,2]\n")])))
    }

    @Test func aFencedJSONAnswerParses() {
        expectEqual(
            answer(stdout: output("```json\n{\"a\": 1}\n```"), json: true, secrets: []),
            .success(.object(["json": .object(["a": .number(1)])])))
        expectEqual(
            answer(stdout: output("\n```\n[true]\n```\n"), json: true, secrets: []),
            .success(.object(["json": .array([.bool(true)])])))
    }

    @Test func anAnswerThatIsntJSONIsRefused() {
        for result in ["Sure, [1,2]", "[1,2] and more", "", "```json\n{\"a\":\n```", "[1] [2]"] {
            expectEqual(
                answer(stdout: output(result), json: true, secrets: []),
                .failure(.jobNotJSON), "\(result)")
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
            expectEqual(
                answer(stdout: stdout, json: false, secrets: []), .failure(.jobFailed),
                "\(stdout)")
            expectEqual(
                answer(stdout: stdout, json: true, secrets: []), .failure(.jobFailed),
                "\(stdout)")
        }
    }

    @Test func theResultIsFiltered() {
        expectEqual(
            answer(stdout: output("it was \(token)"), json: false, secrets: []),
            .success(.object(["text": .string("it was ***")])))
        let json = #"{"\#(token)": ["\#(secret)", "keep"]}"#
        let masked = WireValue.object(["***": .array([.string("***"), .string("keep")])])
        expectEqual(
            answer(stdout: output(json), json: true, secrets: [secret]),
            .success(.object(["json": masked])))
    }
}
