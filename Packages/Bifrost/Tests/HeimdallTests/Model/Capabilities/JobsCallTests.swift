import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The job call as a module makes it, with its args checked against the caps before anything runs,
// read through ModuleCall's parse as the router reads it.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

private func repeated(_ count: Int, _ unit: String = "a") -> String {
    String(repeating: unit, count: count)
}

private func job(_ prompt: String, input: String = "", json: Bool = false) -> ModuleCall {
    .jobs(.job(prompt: prompt, input: input, json: json))
}

@Suite("Jobs calls")
struct JobsCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
            ("llm.job", #"{"prompt":"Sum up"}"#, job("Sum up")),
            (
                "llm.job", #"{"prompt":"Sum up","input":"Some text","json":true}"#,
                job("Sum up", input: "Some text", json: true)
            ),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("llm.job", #"{"prompt":"Sum up","model":"opus"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let rows: [(String, String)] = [
            ("llm.job", #"{"prompt":" \n\t "}"#),
            ("llm.job", #"{"prompt":"\u200b\u202e"}"#),
            ("llm.job", #"{"prompt":"\#(repeated(8_001))"}"#),
            ("llm.job", #"{"prompt":"Sum up","input":"\#(repeated(24_001))"}"#),
            ("llm.job", #"{"prompt":"Sum up","json":"yes"}"#),
            ("llm.job", #"{"prompt":"Sum up","json":1}"#),
            ("llm.job", #"{"prompt":"\u200c\u200d\ufe0f \u00ad"}"#),
            ("llm.job", #"{"prompt":"Sum up","input":5}"#),
            ("llm.job", #"{"input":"Some text"}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let rows: [(String, String)] = [
            ("llm.job", #"{"prompt":"\#(repeated(8_000))","input":"\#(repeated(24_000))"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json).map { _ in true }, .success(true), "\(name)")
        }
    }

    // Job text is the one text that's cleaned rather than refused, and the caps and the blank
    // check read the cleaned text.
    @Test func jobTextIsCleanedNotRefused() throws {
        let call = try parse(
            "llm.job", #"{"prompt":"Sum\u200b up\u202e\n\tthis","input":"a\u202eb\nc\td\u200b"}"#)
        expectEqual(call, .success(job("Sum up\n\tthis", input: "ab\nc\td")))
        let padded = try parse(
            "llm.job",
            #"{"prompt":"\#(repeated(8_000))\u200b","input":"\#(repeated(24_000))\u202e"}"#)
        expectEqual(padded, .success(job(repeated(8_000), input: repeated(24_000))))
    }

    // F2: a job's text is cleaned rather than shown, so a character carrying more than four
    // combining marks is left alone, where notify's and Discuss's text refuse it
    // (aCharacterPiledWithMarksIsRefused in NotifyCallTests and DiscussCallTests).
    @Test func aCharacterPiledWithMarksIsLeftInAJob() throws {
        let five = "a" + repeated(5, #"\u0316"#)
        let piled = "a" + repeated(5, "\u{0316}")
        try expectEqual(parse("llm.job", #"{"prompt":"\#(five)"}"#), .success(job(piled)))
    }
}
