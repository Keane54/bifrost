import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The permissions a module can do without, and the ones a later Bifrost added that this one
// doesn't know. The rows are the ones the build's own check of a manifest has to agree on, apart
// from an unknown id, which it refuses by name as it knows every one it can ship.

struct PermissionCase: Sendable, CustomTestStringConvertible {
    enum Expected: Sendable, Equatable {
        // The known ids and the unknown ones, each with ? after an optional one.
        case taken(known: [String], unknown: [String])
        case refused(ManifestRefusal)
    }

    let name: String
    // The JSON of the manifest's permissions.
    let permissions: String
    let expected: Expected

    var testDescription: String { name }

    static func entry(_ id: String, _ more: String = "") -> String {
        #"{"id":"\#(id)","reason":"To help."\#(more)}"#
    }

    static let optional = #","optional":true"#

    static let all: [PermissionCase] = [
        PermissionCase(
            name: "an optional permission", permissions: "[\(entry("notify", optional))]",
            expected: .taken(known: ["notify?"], unknown: [])),
        PermissionCase(
            name: "an unknown optional one, with keys of its own",
            permissions: "[\(entry("notify")),"
                + "\(entry("calendar-read", optional + #","calendars":["work"]"#))]",
            expected: .taken(known: ["notify"], unknown: ["calendar-read?"])),
        PermissionCase(
            name: "optional false", permissions: "[\(entry("notify", #","optional":false"#))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "optional null", permissions: "[\(entry("notify", #","optional":null"#))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an unknown one with optional false",
            permissions: "[\(entry("calendar-read", #","optional":false"#))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an unknown optional one with no reason",
            permissions: #"[{"id":"calendar-read","optional":true}]"#,
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an unknown optional one twice",
            permissions: "[\(entry("calendar-read", optional)),"
                + "\(entry("calendar-read", optional))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an id of 41 characters",
            permissions: "[\(entry(String(repeating: "a", count: 41), optional))]",
            expected: .refused(.unknownPermission(String(repeating: "a", count: 40)))),
        PermissionCase(
            name: "32 entries",
            permissions: "["
                + (1...32).map { entry("later-\($0)", optional) }.joined(separator: ",") + "]",
            expected: .taken(known: [], unknown: (1...32).map { "later-\($0)?" })),
        PermissionCase(
            name: "33 entries",
            permissions: "["
                + (1...33).map { entry("later-\($0)", optional) }.joined(separator: ",") + "]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "llm-jobs-auto that needs an optional llm-jobs",
            permissions: "[\(entry("llm-jobs", optional)),\(entry("llm-jobs-auto"))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an optional llm-jobs-auto with no llm-jobs",
            permissions: "[\(entry("llm-jobs-auto", optional))]",
            expected: .refused(.badPermissions)),
        PermissionCase(
            name: "an optional llm-jobs-auto beside llm-jobs",
            permissions: "[\(entry("llm-jobs")),\(entry("llm-jobs-auto", optional))]",
            expected: .taken(known: ["llm-jobs", "llm-jobs-auto?"], unknown: [])),
        PermissionCase(
            name: "both llm-jobs optional",
            permissions: "[\(entry("llm-jobs", optional)),\(entry("llm-jobs-auto", optional))]",
            expected: .taken(known: ["llm-jobs?", "llm-jobs-auto?"], unknown: [])),
    ]
}

@Suite("Optional permissions")
struct OptionalPermissionTests {
    static func json(permissions: String) -> Data {
        Data(
            (#"{"id":"notes","name":"Notes","framework":1,"version":"1.0.0","#
                + #""panels":[{"id":"main","title":"Notes"}],"permissions":\#(permissions)}"#)
                .utf8)
    }

    @Test(arguments: PermissionCase.all)
    func aManifestsPermissionsReadAsTheTableSays(_ row: PermissionCase) {
        let result = ModuleManifest.parse(Self.json(permissions: row.permissions))
        switch row.expected {
        case .refused(let refusal):
            #expect(result == .failure(refusal))
        case .taken(let known, let unknown):
            let manifest = try? result.get()
            #expect(
                manifest?.permissions.map { $0.permission.rawValue + ($0.optional ? "?" : "") }
                    == known)
            #expect(
                manifest?.unknownPermissions.map { $0.id + ($0.optional ? "?" : "") } == unknown)
        }
    }

    // What a later Bifrost's permission says about itself comes back from the stores as it went
    // in, so nothing of it is lost on the way back up.
    @Test func anUnknownPermissionComesBackFromTheStoresWhole() throws {
        let entry = PermissionCase.entry(
            "calendar-read", PermissionCase.optional + #","calendars":["work"]"#)
        let list = "[\(entry),\(PermissionCase.entry("notify", PermissionCase.optional))]"
        let parsed = try ModuleManifest.parse(Self.json(permissions: list)).get()
        let stored = try JSONEncoder().encode(parsed)
        #expect(ModuleManifest.parse(stored, stored: true) == .success(parsed))
        #expect(try JSONDecoder().decode(ModuleManifest.self, from: stored) == parsed)
        let raw = try JSONDecoder().decode(WireValue.self, from: Data(entry.utf8))
        #expect(parsed.unknownPermissions.map(\.raw) == [raw])
    }

    // Nothing the user can allow comes of a permission this Bifrost doesn't know, so the module
    // isn't asked about it, and an optional one it does know is asked for like any other.
    @Test func onlyAKnownPermissionIsAskedFor() throws {
        let list = "[\(PermissionCase.entry("calendar-read", PermissionCase.optional)),"
            + "\(PermissionCase.entry("notify", PermissionCase.optional))]"
        let manifest = try ModuleManifest.parse(Self.json(permissions: list)).get()
        var grants = ModuleGrants()
        #expect(grants.unapproved(in: manifest) == [.notify])
        #expect(!grants.has(.notify, in: manifest))
        grants.allow(manifest)
        #expect(grants.has(.notify, in: manifest))
        #expect(grants.unapproved(in: manifest).isEmpty)
    }
}
