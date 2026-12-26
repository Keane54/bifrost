import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Storage's calls as a module makes them, with their names and args checked against the caps
// before anything runs, read through ModuleCall's parse as the router reads them.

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

@Suite("Storage calls")
struct StorageCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
            ("storage.get", #"{"key":"notes.v1_a-b"}"#, .storage(.get(key: "notes.v1_a-b"))),
            (
                "storage.set", #"{"key":"a","value":[1,"b"]}"#,
                .storage(.set(key: "a", value: .array([.number(1), .string("b")])))
            ),
            ("storage.set", #"{"key":"a","value":null}"#, .storage(.set(key: "a", value: .null))),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped, as the module of a call only
    // ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"a","module":"b"}"#),
            ("storage.set", #"{"key":"a","value":1,"module":"b"}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"\#(repeated(65))"}"#),
            ("storage.get", #"{"key":"a/b"}"#),
            ("storage.get", #"{"key":""}"#),
            ("storage.get", #"{"key":"Notes"}"#),
            ("storage.get", #"{"key":5}"#),
            ("storage.get", "{}"),
            ("storage.set", #"{"key":"\#(repeated(65))","value":1}"#),
            ("storage.set", #"{"key":"a"}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edge of the key's cap passes.
    @Test func eachCapItselfFits() throws {
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"\#(repeated(64))"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json).map { _ in true }, .success(true), "\(name)")
        }
    }
}
