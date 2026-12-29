import BifrostFoundation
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

    // A config nobody changed writes nothing.
    @Test func itStartsWithoutTheDetails() {
        #expect(!OverviewConfig.standard.showsDetails)
        expectEqual(OverviewConfig.standard.json, [:])
        expectEqual(OverviewConfig.parse([:]), .standard)
        #expect(OverviewConfig.parse("x") == nil)
    }

    // The tabs do nothing any more, and an older Bifrost still finds them after a change.
    @Test func theTabsOfAnOlderBifrostStay() throws {
        var config = try #require(OverviewConfig.parse(Self.old))
        #expect(config.showsDetails)
        expectEqual(config.json, Self.old)
        config.showsDetails = false
        var fields = try #require(Self.old.object)
        fields["details"] = nil
        expectEqual(config.json, .object(fields))
    }
}
