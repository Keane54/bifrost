// What the user hears about the checks of a round (docs/behaviour/reviews.md, "Checks that
// couldn't run").
import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the note on the checks of a round")
struct ChecksNoteTests {
    static let home = "/Users/me"
    static let foo = RefusedPlace("/Users/me/.foo", .closed)
    static let access = RoundAccess(
        closedTools: [ClosedTool(name: "npm", folder: "/Users/me/tools")])

    static func tip(
        _ state: ChecksState?, _ missed: [ChecksClaim.Missed] = [], record: RoundRecord?,
        access: RoundAccess = RoundAccess()
    ) -> String? {
        ChecksNote(
            ChecksClaim(state: state, missed: missed), record: record, access: access, home: home
        )?.tip
    }

    // A folder is named only when the record shows that the sandbox refused it, since the
    // session's word alone could talk somebody into opening one.
    @Test func aFolderNeedsTheRecord() {
        let missed = [ChecksClaim.Missed("make test", path: "/Users/me/.foo/a")]
        #expect(
            Self.tip(.blocked, missed, record: RoundRecord(places: [Self.foo]))
                == "\"make test\" couldn't run, as ~/.foo is closed to rounds. You can open a "
                + "folder in Settings > Reviews.")
        for record in [RoundRecord(), nil] {
            #expect(
                Self.tip(.blocked, missed, record: record) == "\"make test\" couldn't run.")
        }
    }

    // A result that a closed folder makes doubtful says so, whatever the session said of it.
    @Test func aRefusalTheResultLeftOut() {
        let record = RoundRecord(places: [Self.foo])
        let end = " You can open a folder in Settings > Reviews."
        #expect(
            Self.tip(.passed, record: record)
                == "~/.foo was closed while the checks ran, so don't rely on them." + end)
        #expect(
            Self.tip(.failed, record: record)
                == "The checks failed while ~/.foo was closed, so it may not be the code." + end)
        #expect(Self.tip(ChecksState.none, record: record) == nil)
    }

    // Checks that ran with nothing refused need no note, and neither does a login file or a cache
    // that a tool looked for in passing.
    @Test func nothingToSay() {
        #expect(Self.tip(.passed, record: RoundRecord()) == nil)
        #expect(Self.tip(.failed, record: RoundRecord()) == nil)
        let passing = RoundRecord(places: [
            RefusedPlace("/Users/me/.npmrc", .secret),
            RefusedPlace("/Users/me/Library/Caches/a", .written),
        ])
        #expect(Self.tip(.passed, record: passing) == nil)
        #expect(Self.tip(.blocked, record: RoundRecord()) == "Some checks couldn't run.")
    }

    // A tool that isn't there because its folder is closed, from the check's name or the record.
    @Test func aClosedTool() {
        let why = "npm is in ~/tools, which is closed to rounds"
        let end = " You can open a folder in Settings > Reviews."
        #expect(
            Self.tip(.blocked, [.init("npm test")], record: nil, access: Self.access)
                == "\"npm test\" couldn't run, as \(why)." + end)
        #expect(
            Self.tip(.passed, record: RoundRecord(tools: ["npm"]), access: Self.access)
                == "\(why), so it couldn't run." + end)
        #expect(Self.tip(.passed, record: RoundRecord(), access: Self.access) == nil)
        #expect(
            Self.tip(.passed, record: RoundRecord(others: ["npm"]), access: Self.access)
                == "\(why), so the checks may have run with another version of it." + end)
    }

    // An entry that Bifrost can't use is left out, so it never costs a good fix.
    @Test func aBadEntryIsLeftOut() {
        let text = """
            {"checks": "blocked", "couldNotRun": [{"check": "a test", "path": null}, "x", {},
            {"check": ""}, {"check": "two\\nlines"},
            {"check": "\(String(repeating: "a", count: 81))"},
            {"check": "b", "path": "/Users/me/.foo"}]}
            """
        #expect(
            ChecksClaim(Data(text.utf8))
                == ChecksClaim(
                    state: .blocked,
                    missed: [.init("a test"), .init("b", path: "/Users/me/.foo")]))
        #expect(ChecksClaim(Data("[]".utf8)) == ChecksClaim(state: nil))
    }

    @Test func theNoteIsStored() {
        let note = ChecksNote(tip: "Some checks couldn't run.", refused: ["~/.foo"])
        var dropped = DroppedFields()
        #expect(ChecksNote(stored: note.stored, dropped: &dropped) == note)
        #expect(ChecksNote(stored: ["tip": ""], dropped: &dropped) == nil)
    }
}
