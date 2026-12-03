import Foundation
import Testing

@testable import Heimdall

// What the user allowed for a module, against what its manifest asks for.

private func manifest(_ permissions: [ModulePermission]) -> ModuleManifest {
    ModuleManifest(
        id: "finder", name: "Finder", framework: 1,
        panels: [ModulePanel(id: "main", title: "Finder")],
        permissions: permissions.map { PermissionRequest(permission: $0, reason: "To help.") })
}

private func granted(
    _ allowed: Set<ModulePermission>, removed: Set<ModulePermission> = []
) -> ModuleGrants {
    var grants = ModuleGrants()
    grants.allowed = allowed
    grants.removed = removed
    return grants
}

@Suite("Module grants")
struct ModuleGrantsTests {
    @Test func onlyAllowedAndNotRemovedCount() {
        let finder = manifest([.notify, .readUsage, .discuss])
        let grants = granted([.notify, .readUsage], removed: [.readUsage])
        #expect(grants.has(.notify, in: finder))
        #expect(!grants.has(.readUsage, in: finder))
        #expect(!grants.has(.discuss, in: finder))
        #expect(!ModuleGrants().has(.notify, in: finder))
    }

    @Test func aPermissionTheManifestDroppedDoesntCount() {
        let grants = granted([.notify, .readSessions])
        let later = manifest([.readSessions])
        #expect(!grants.has(.notify, in: later))
        #expect(grants.has(.readSessions, in: later))
    }

    @Test func autoNeedsJobs() {
        let finder = manifest([.jobs, .jobsAuto])
        #expect(granted([.jobs, .jobsAuto]).has(.jobsAuto, in: finder))
        #expect(!granted([.jobsAuto]).has(.jobsAuto, in: finder))
        var grants = ModuleGrants()
        grants.allow(finder)
        grants.set(.jobs, on: false)
        #expect(!grants.has(.jobsAuto, in: finder))
        grants.set(.jobs, on: true)
        #expect(grants.has(.jobsAuto, in: finder))
    }

    // A Reload that asks for more is allowed as a whole, and the one the user turned off stays
    // off until they turn it back on.
    @Test func allowKeepsRemovedOnesRemoved() {
        var grants = ModuleGrants()
        grants.allow(manifest([.notify, .readUsage]))
        grants.set(.notify, on: false)
        let reloaded = manifest([.notify, .readUsage, .discuss])
        grants.allow(reloaded)
        #expect(!grants.has(.notify, in: reloaded))
        #expect(grants.has(.readUsage, in: reloaded))
        #expect(grants.has(.discuss, in: reloaded))
        grants.set(.notify, on: true)
        #expect(grants.has(.notify, in: reloaded))
        #expect(grants.removed.isEmpty)
    }

    // An accepted Reload of a version that no longer asks for a permission forgets its grant, so
    // a later version that wants it back has to ask again.
    @Test func aDroppedPermissionIsAskedAgainWhenItComesBack() {
        let first = manifest([.notify, .discuss])
        var grants = ModuleGrants()
        grants.allow(first)
        grants.allow(manifest([.notify]))
        #expect(grants.unapproved(in: first) == [.discuss])
        #expect(!grants.has(.discuss, in: first))
        #expect(grants.has(.notify, in: first))
    }

    // A module that asks for nothing needs no approval, and one the user removed isn't asked
    // again. The rest come in the list's order.
    @Test func unapprovedListsOnlyNewOnes() {
        #expect(ModuleGrants().unapproved(in: manifest([])) == [])
        #expect(ModuleGrants().unapproved(in: manifest([.discuss, .notify])) == [.notify, .discuss])
        var grants = ModuleGrants()
        grants.allow(manifest([.notify, .readUsage]))
        grants.set(.readUsage, on: false)
        #expect(grants.unapproved(in: manifest([.notify, .readUsage])) == [])
        #expect(grants.unapproved(in: manifest([.discuss, .notify, .readUsage])) == [.discuss])
    }

    // heimdall.json gets each list in the same order every save, and an id from a later Bifrost
    // is dropped rather than losing the module's other grants.
    @Test func grantsSaveInOrderAndSkipUnknownIDs() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let grants = granted([.discuss, .notify, .readUsage], removed: [.jobs])
        let text = String(decoding: try encoder.encode(grants), as: UTF8.self)
        #expect(text == #"{"allowed":["notify","read-usage","discuss"],"removed":["llm-jobs"]}"#)
        let later = Data(#"{"allowed":["notify","slack-read"],"removed":["slack-read"]}"#.utf8)
        #expect(try JSONDecoder().decode(ModuleGrants.self, from: later) == granted([.notify]))
    }

    // A hand-edited heimdall.json can put one permission in both lists, and it counts as removed.
    @Test func aPermissionInBothListsCountsAsRemoved() throws {
        let both = Data(#"{"allowed":["notify","discuss"],"removed":["notify"]}"#.utf8)
        let grants = try JSONDecoder().decode(ModuleGrants.self, from: both)
        #expect(grants == granted([.discuss], removed: [.notify]))
    }
}
