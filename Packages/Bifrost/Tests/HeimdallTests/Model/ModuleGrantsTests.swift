import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What the user allowed for a module, against what its manifest asks for.

// A manifest asking for these permissions, with open-links naming hosts when it's one of them.
private func manifest(_ permissions: [ModulePermission], hosts: [String] = []) -> ModuleManifest {
    ModuleManifest(
        id: "finder", name: "Finder", framework: 1,
        panels: [ModulePanel(id: "main", title: "Finder")],
        permissions: permissions.map {
            PermissionRequest(
                permission: $0, reason: "To help.", hosts: $0 == .openLinks ? hosts : [])
        })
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
        expectEqual(grants.unapproved(in: first), [.discuss])
        #expect(!grants.has(.discuss, in: first))
        #expect(grants.has(.notify, in: first))
    }

    // A module that asks for nothing needs no approval, and one the user removed isn't asked
    // again. The rest come in the list's order.
    @Test func unapprovedListsOnlyNewOnes() {
        expectEqual(ModuleGrants().unapproved(in: manifest([])), [])
        expectEqual(
            ModuleGrants().unapproved(in: manifest([.discuss, .notify])), [.notify, .discuss])
        var grants = ModuleGrants()
        grants.allow(manifest([.notify, .readUsage]))
        grants.set(.readUsage, on: false)
        expectEqual(grants.unapproved(in: manifest([.notify, .readUsage])), [])
        expectEqual(grants.unapproved(in: manifest([.discuss, .notify, .readUsage])), [.discuss])
    }

    // heimdall.json gets each list in the same order every save, and an id from a later Bifrost
    // gives the module nothing and stays out of the way of its other grants.
    @Test func grantsSaveInOrderAndUnknownIDsGiveNothing() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let grants = granted([.discuss, .notify, .readUsage], removed: [.jobs])
        let text = String(decoding: try encoder.encode(grants), as: UTF8.self)
        expectEqual(text, #"{"allowed":["notify","read-usage","discuss"],"removed":["llm-jobs"]}"#)
        let later = Data(
            #"{"allowed":["notify","calendar-read"],"removed":["calendar-read"]}"#.utf8)
        let read = try JSONDecoder().decode(ModuleGrants.self, from: later)
        #expect(read.allowed == [.notify] && read.removed.isEmpty)
        #expect(read.unknownAllowed.isEmpty && read.unknownRemoved == ["calendar-read"])
    }

    // A hand-edited heimdall.json can put one permission in both lists, and it counts as removed.
    @Test func aPermissionInBothListsCountsAsRemoved() throws {
        let both = Data(#"{"allowed":["notify","discuss"],"removed":["notify"]}"#.utf8)
        let grants = try JSONDecoder().decode(ModuleGrants.self, from: both)
        expectEqual(grants, granted([.discuss], removed: [.notify]))
    }

    // MARK: The record's targets

    // A record keeps nil hosts apart from none: nil until the user allows open-links, and an
    // empty list once they've allowed one that names no host. Both go out and come back as they
    // were, and a record from before either key reads as no channels and nil.
    @Test func hostsKeepNeverAllowedApartFromNone() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let both = granted([.openLinks, .slackRead])
        let never = ModuleRecord(grants: both)
        let none = ModuleRecord(grants: both, hosts: [])
        let named = ModuleRecord(
            grants: both, channels: ["T0EXAMPLE1": ["C0123ABCD"]], hosts: ["example.com"])
        let text = String(decoding: try encoder.encode(never), as: UTF8.self)
        #expect(text.contains(#""workspaces":{}"#) && text.contains(#""hosts":null"#))
        let noneText = String(decoding: try encoder.encode(none), as: UTF8.self)
        #expect(noneText.contains(#""hosts":[]"#))
        for record in [never, none, named] {
            let back = try JSONDecoder().decode(ModuleRecord.self, from: encoder.encode(record))
            expectEqual(back, record)
        }
        let old = Data(#"{"grants":{"allowed":["notify"],"removed":[]},"jobsToday":1}"#.utf8)
        let read = try JSONDecoder().decode(ModuleRecord.self, from: old)
        #expect(read.channels == [] && read.hosts == nil)
    }

    // R10: a hand-edited heimdall.json can't widen what a module reaches. A channel that isn't a
    // channel id, a repeat and any past 20 in a workspace are dropped, and so are a workspace that
    // isn't a team's id, one that's left with no channels, a host Load wouldn't take, a
    // repeat and any past 10. A list of the wrong type reads as none, and never as hosts the user
    // hasn't been asked about, while what they allowed and turned off stays.
    @Test func aHandEditedRecordCantWidenItsTargets() throws {
        let valid = (0..<25).map { String(format: "C%08d", $0) }
        let channels = ["D0123ABCD", "G0123ABCD", "C0123abcd", "#general", "C01", valid[0]]
            + valid
        let goodHosts = (0..<12).map { "h\($0).example" }
        let hosts = ["localhost", "*.com", "Example.com", "10.0.0.1", goodHosts[0]] + goodHosts
        let fields: [String: Any] = [
            "grants": ["allowed": ["open-links", "slack-read"], "removed": [String]()],
            "settings": [
                "open-links": ["hosts": hosts],
                "slack-read": [
                    "workspaces": [
                        "T0EXAMPLE1": channels, "T0EXAMPLE2": ["D0123ABCD"], "t0example3": valid,
                        "E0EXAMPLE4": valid, "": valid, "T0EXAMPLE5": "C0123ABCD",
                    ]
                ],
            ],
        ]
        let json = try JSONSerialization.data(withJSONObject: fields)
        let record = try JSONDecoder().decode(ModuleRecord.self, from: json)
        let kept = ModuleRecord(channels: ["T0EXAMPLE1": Array(valid.prefix(20))])
        expectEqual(record.settings.slack, kept.settings.slack)
        expectEqual(record.channels.count, 20)
        expectEqual(record.hosts, Array(goodHosts.prefix(10)))
        let grants = #""grants":{"allowed":["open-links","slack-read"],"removed":["notify"]}"#
        let lists = [
            (#""C0123ABCD""#, #""example.com""#), (#"{"T0EXAMPLE1":[1]}"#, "[1]"),
            (#"["C0123ABCD"]"#, "7"),
        ]
        for bad in lists {
            let settings = #""settings":{"open-links":{"hosts":\#(bad.1)},"#
                + #""slack-read":{"workspaces":\#(bad.0)}}"#
            let read = try JSONDecoder().decode(
                ModuleRecord.self, from: Data("{\(grants),\(settings)}".utf8))
            #expect(!read.keepsChannels && read.hosts == [], "\(bad)")
            expectEqual(read.grants.allowed, [.openLinks, .slackRead], "\(bad)")
            expectEqual(read.grants.removed, [.notify], "\(bad)")
        }
    }

    // While open-links is granted, a manifest that names a host the user hasn't allowed asks for
    // it again, as a raised job cap does, and one that names fewer asks nothing. Only the hosts
    // in both count meanwhile, and none at all while open-links isn't granted.
    @Test func aNewHostAsksForOpenLinksAgain() {
        var record = ModuleRecord(hosts: ["example.com", "*.example.org"])
        let first = manifest([.notify, .openLinks], hosts: ["example.com", "*.example.org"])
        record.grants.allow(first)
        expectEqual(record.unapproved(in: first, standardCap: 50), [])
        expectEqual(record.allowedHosts(in: first), ["example.com", "*.example.org"])

        let more = manifest([.notify, .openLinks], hosts: ["b.example", "example.com"])
        expectEqual(record.unapproved(in: more, standardCap: 50), [.openLinks])
        expectEqual(record.allowedHosts(in: more), ["example.com"])
        let fewer = manifest([.notify, .openLinks], hosts: ["*.example.org"])
        expectEqual(record.unapproved(in: fewer, standardCap: 50), [])
        expectEqual(record.allowedHosts(in: fewer), ["*.example.org"])
        let none = manifest([.notify, .openLinks])
        expectEqual(record.unapproved(in: none, standardCap: 50), [])
        expectEqual(record.allowedHosts(in: none), [])

        // A new permission and a new host both show, in the approval's order.
        let both = manifest([.discuss, .openLinks, .notify], hosts: ["b.example"])
        expectEqual(record.unapproved(in: both, standardCap: 50), [.discuss, .openLinks])

        record.grants.set(.openLinks, on: false)
        expectEqual(record.unapproved(in: more, standardCap: 50), [])
        #expect(record.allowedHosts(in: more) == nil)
        #expect(ModuleRecord().allowedHosts(in: first) == nil)
    }

    @Test func channelsAreChannelIDsOnlyAndTwentyAtMost() {
        let valid = (0..<22).map { String(format: "C%08d", $0) }
        let given = ["D0123ABCD", valid[1], "G0123ABCD", valid[1], "U0123ABCD"] + valid
        expectEqual(ModuleRecord.chosen(given), Array([valid[1], valid[0]] + valid[2..<20]))
        expectEqual(ModuleRecord.chosen([]), [])
    }
}
