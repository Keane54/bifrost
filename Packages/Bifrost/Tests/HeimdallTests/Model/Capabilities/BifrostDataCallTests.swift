import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// bifrost-data's calls as a module makes them, which take no args at all, read through
// ModuleCall's parse as the router reads them.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

@Suite("Bifrost data calls")
struct BifrostDataCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
            ("sessions.list", "{}", .bifrostData(.sessions)),
            ("usage.get", "{}", .bifrostData(.usage)),
            ("serviceStatus.get", "{}", .bifrostData(.serviceStatus)),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped, and so are args that aren't an
    // object, as the module of a call only ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("sessions.list", #"{"x":1}"#),
            ("usage.get", #"{"module":"b"}"#),
            ("serviceStatus.get", #"{"x":1}"#),
            ("sessions.list", "[]"),
            ("sessions.list", "null"),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }
}
