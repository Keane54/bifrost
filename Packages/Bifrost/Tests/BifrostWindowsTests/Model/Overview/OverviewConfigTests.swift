import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

// What an Overview remembers (docs/behaviour/overview.md, "What an Overview remembers"). The files
// that earlier versions wrote are in EarlierFilesTests.
@Suite("overview config")
struct OverviewConfigTests {
    // An Overview as 2.2 saved it, with its tabs and the details open.
    private static let old: JSONValue = [
        "active": "t2", "name": "Mine", "nextTab": 3, "details": true,
        "tabs": [
            ["id": "t1", "name": "All", "columns": ["kind", "name"], "widths": ["name": 220]],
            ["id": "t2", "name": "Work", "filter": ["states": ["working"], "boxOnly": true]],
        ],
    ]

    // Parked and Dismissed start folded, and a config nobody changed writes nothing.
    @Test func itStartsWithTheQuietGroupsFolded() {
        expectEqual(OverviewConfig.standard.folded, [.dismissed, .parked])
        #expect(!OverviewConfig.standard.showsDetails)
        expectEqual(OverviewConfig.standard.json, [:])
        expectEqual(OverviewConfig.parse([:]), .standard)
        #expect(OverviewConfig.parse("x") == nil)
    }

    @Test func whatSomebodyChangedParsesBack() throws {
        var config = OverviewConfig.standard
        config.showsDetails = true
        config.folded = [.idle, .parked]
        expectEqual(config.json, ["details": true, "folded": ["idle", "parked"]])
        expectEqual(OverviewConfig.parse(config.json), config)
        // All of them open is something too.
        config.folded = []
        expectEqual(OverviewConfig.parse(config.json), config)
    }

    // The tabs do nothing any more, and an older Bifrost still finds them after a change.
    @Test func theTabsOfAnOlderBifrostStay() throws {
        var config = try #require(OverviewConfig.parse(Self.old))
        #expect(config.showsDetails)
        expectEqual(config.folded, OverviewConfig.standard.folded)
        expectEqual(config.json, Self.old)
        config.folded.insert(.working)
        let saved = try #require(config.json.object)
        for (key, value) in try #require(Self.old.object) { expectEqual(saved[key], value) }
        expectEqual(saved["folded"], ["working", "dismissed", "parked"])
    }

    // A later version can have a group this one doesn't.
    @Test func aGroupNobodyKnowsIsLeftOut() {
        expectEqual(OverviewConfig.parse(["folded": ["idle", "later", 3]])?.folded, [.idle])
    }
}
