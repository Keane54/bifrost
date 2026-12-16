import BifrostModuleHostCore
import Foundation
import Testing

@testable import Heimdall

// The calls a module can make, with their names and args checked against the caps before
// anything runs.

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

@Suite("Module calls")
struct ModuleCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
        ]
        for (name, json, call) in rows {
            #expect(try parse(name, json) == .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped, as the module of a call only
    // ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func callNamesMatchExactly() throws {
        let names = [
            "Storage.get", "storage.get ", "storage.GET", "storage.get\u{200B}", "", "claude.job",
            "storage",
        ]
        for name in names {
            #expect(try parse(name, #"{"key":"a"}"#) == .failure(.unknownCall), "\(name)")
            #expect(ModuleCall.permission(forName: name) == nil, "\(name)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let rows: [(String, String)] = [
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let rows: [(String, String)] = [
        ]
        for (name, json) in rows {
            #expect(try parse(name, json).map { _ in true } == .success(true), "\(name)")
        }
    }

    // F2: a title with a character carrying more than four combining marks is refused.
    @Test func aCharacterPiledWithMarksIsRefused() throws {
        let rows: [(String, String)] = [
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(json)")
        }
    }

    @Test func theRightPermissionGoesWithEachName() {
        let rows: [(String, ModulePermission?)] = [
            ("storage.get", nil), ("storage.set", nil), ("notify", .notify),
            ("sessions.list", .readSessions), ("usage.get", .readUsage),
            ("serviceStatus.get", .readServiceStatus), ("llm.job", .jobs),
            ("discuss.request", .discuss), ("slack.channels", .slackRead),
            ("slack.history", .slackRead), ("slack.thread", .slackRead),
            ("slack.user", .slackRead),
        ]
        #expect(ModuleCall.Name.allCases.map(\.rawValue) == rows.map { $0.0 })
        for (name, permission) in rows {
            #expect(ModuleCall.permission(forName: name) == .some(permission), "\(name)")
        }
    }
}
