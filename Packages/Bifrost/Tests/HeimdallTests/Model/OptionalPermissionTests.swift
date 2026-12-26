import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The permissions a module can do without, and the ones a later Bifrost added that this one
// doesn't know.
@Suite("Optional permissions")
struct OptionalPermissionTests {
    static func json(permissions: String) -> Data {
        Data(
            (#"{"id":"notes","name":"Notes","framework":1,"version":"1.0.0","#
                + #""panels":[{"id":"main","title":"Notes"}],"permissions":\#(permissions)}"#)
                .utf8)
    }

    @Test(arguments: try PermissionCase.all())
    func aManifestsPermissionsReadAsTheSharedTableSays(_ row: PermissionCase) throws {
        let permissions = String(
            decoding: try JSONEncoder().encode(row.permissions), as: UTF8.self)
        let result = ModuleManifest.parse(Self.json(permissions: permissions))
        guard case .success(let manifest) = result else {
            expectEqual(result, .failure(row.refusal ?? .notJSON))
            return
        }
        let marked = { (id: String, optional: Bool) in optional ? id + "?" : id }
        #expect(row.refusal == nil)
        expectEqual(
            manifest.permissions.map { marked($0.permission.rawValue, $0.optional) }, row.known)
        expectEqual(manifest.unknownPermissions.map { marked($0.id, $0.optional) }, row.unknown)
    }

    // What a later Bifrost's permission says about itself comes back from the stores as it went
    // in, so nothing of it is lost on the way back up.
    @Test func anUnknownPermissionComesBackFromTheStoresWhole() throws {
        let entry = PermissionCase.entry(
            "calendar-read", PermissionCase.optional + #","calendars":["work"]"#)
        let list = "[\(entry),\(PermissionCase.entry("notify", PermissionCase.optional))]"
        let parsed = try ModuleManifest.parse(Self.json(permissions: list)).get()
        let stored = try JSONEncoder().encode(parsed)
        expectEqual(ModuleManifest.parse(stored, stored: true), .success(parsed))
        try expectEqual(JSONDecoder().decode(ModuleManifest.self, from: stored), parsed)
        let raw = try JSONDecoder().decode(WireValue.self, from: Data(entry.utf8))
        expectEqual(parsed.unknownPermissions.map(\.raw), [raw])
    }

    // Nothing the user can allow comes of a permission this Bifrost doesn't know, so the module
    // isn't asked about it, and an optional one it does know is asked for like any other.
    @Test func onlyAKnownPermissionIsAskedFor() throws {
        let list = "[\(PermissionCase.entry("calendar-read", PermissionCase.optional)),"
            + "\(PermissionCase.entry("notify", PermissionCase.optional))]"
        let manifest = try ModuleManifest.parse(Self.json(permissions: list)).get()
        var grants = ModuleGrants()
        expectEqual(grants.unapproved(in: manifest), [.notify])
        #expect(!grants.has(.notify, in: manifest))
        grants.allow(manifest)
        #expect(grants.has(.notify, in: manifest))
        #expect(grants.unapproved(in: manifest).isEmpty)
    }
}
