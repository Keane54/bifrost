import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Notify's call as a module makes it, with its args checked against the caps before anything
// runs, read through ModuleCall's parse as the router reads it.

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

@Suite("Notify calls")
struct NotifyCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
            ("notify", #"{"title":"Hello"}"#, .notify(.notify(title: "Hello", body: ""))),
            (
                "notify", #"{"title":"Hello","body":"One\nTwo"}"#,
                .notify(.notify(title: "Hello", body: "One\nTwo"))
            ),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("notify", #"{"title":"Hello","subtitle":"Hi"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let rows: [(String, String)] = [
            ("notify", #"{"title":"\#(repeated(81))"}"#),
            ("notify", #"{"title":"One\nTwo"}"#),
            ("notify", #"{"title":"Hello\u202e"}"#),
            ("notify", #"{"title":""}"#),
            ("notify", #"{"body":"Hi"}"#),
            ("notify", #"{"title":"Hello","body":"\#(repeated(301))"}"#),
            ("notify", #"{"title":"Hello","body":"One\tTwo"}"#),
            ("notify", #"{"title":"Hello","body":null}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let rows: [(String, String)] = [
            ("notify", #"{"title":"\#(repeated(80))","body":"\#(repeated(300))"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json).map { _ in true }, .success(true), "\(name)")
        }
    }

    // F2: a title with a character carrying more than four combining marks is refused.
    @Test func aCharacterPiledWithMarksIsRefused() throws {
        let five = "a" + repeated(5, #"\u0316"#)
        let rows: [(String, String)] = [
            ("notify", #"{"title":"\#(five)"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(json)")
        }
    }
}
