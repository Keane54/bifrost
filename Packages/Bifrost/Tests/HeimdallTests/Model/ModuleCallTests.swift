import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The calls a module can make, by their names, before anything runs. Each capability's own args
// and caps are in its XCallTests, beside its spec.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

@Suite("Module calls")
struct ModuleCallTests {
    @Test func callNamesMatchExactly() throws {
        let names = [
            "Storage.get", "storage.get ", "storage.GET", "storage.get\u{200B}", "", "claude.job",
            "storage",
        ]
        for name in names {
            try expectEqual(parse(name, #"{"key":"a"}"#), .failure(.unknownCall), "\(name)")
            #expect(ModuleCall.permission(forName: name) == nil, "\(name)")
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
        let names =
            StorageCall.Name.allCases.map(\.rawValue) + NotifyCall.Name.allCases.map(\.rawValue)
            + BifrostDataCall.Name.allCases.map(\.rawValue) + JobsCall.Name.allCases.map(\.rawValue)
            + DiscussCall.Name.allCases.map(\.rawValue) + SlackCall.Name.allCases.map(\.rawValue)
        expectEqual(names, rows.map { $0.0 })
        for (name, permission) in rows {
            expectEqual(ModuleCall.permission(forName: name), .some(permission), "\(name)")
        }
    }
}
