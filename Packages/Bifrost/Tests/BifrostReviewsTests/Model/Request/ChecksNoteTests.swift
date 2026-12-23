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
        access: RoundAccess = RoundAccess(), before: [RefusedPlace] = [], hasFix: Bool = false
    ) -> String? {
        ChecksNote(
            ChecksClaim(state: state, missed: missed, hasFix: hasFix), record: record,
            access: access, home: home, before: before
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
        var dropped = DroppedFields()
        for tip in ["Some checks couldn't run.", nil] {
            let note = ChecksNote(tip: tip, refused: [Self.foo])
            #expect(ChecksNote(stored: note.stored, dropped: &dropped) == note)
        }
        #expect(ChecksNote(stored: ["tip": ""], dropped: &dropped) == nil)
        #expect(ChecksNote(stored: [:], dropped: &dropped) == nil)
    }

    // The next rounds leave the check alone that a folder stopped, so their record shows nothing.
    // The note still names the folder and keeps it for the round after, until it's open, and it
    // never makes a result doubtful that had nothing refused.
    @Test func aRefusalLastsUntilTheFolderIsOpen() throws {
        let missed = [ChecksClaim.Missed("make test", path: "~/.foo")]
        var before = [Self.foo]
        for _ in 1...3 {
            let note = try #require(
                ChecksNote(
                    ChecksClaim(state: .blocked, missed: missed), record: RoundRecord(),
                    access: RoundAccess(), home: Self.home, before: before))
            #expect(
                note.tip == "\"make test\" couldn't run, as ~/.foo is closed to rounds. You can "
                    + "open a folder in Settings > Reviews.")
            #expect(note.refused == [Self.foo])
            before = note.refused
        }
        let quiet = ChecksNote(
            ChecksClaim(state: .passed), record: RoundRecord(checks: .passed(["npm test"])),
            access: RoundAccess(), home: Self.home, before: before)
        #expect(quiet == ChecksNote(tip: nil, refused: [Self.foo]))
        let open = RoundAccess(folders: ["/Users/me/.foo"])
        #expect(
            ChecksNote(
                ChecksClaim(state: .passed), record: RoundRecord(checks: .passed(["a"])),
                access: open, home: Self.home, before: before) == nil)
        #expect(
            Self.tip(.blocked, missed, record: RoundRecord(), access: open, before: before)
                == "\"make test\" couldn't run.")
    }

    // A fix that goes with no check behind it says so on the row, whatever the session said.
    @Test func aFixThatNobodyTested() {
        let none = "No checks ran on this fix."
        let quiet = RoundRecord(checks: .notTried)
        #expect(Self.tip(ChecksState.none, record: quiet, hasFix: true) == none)
        #expect(Self.tip(.passed, record: quiet, hasFix: true) == none)
        #expect(Self.tip(ChecksState.none, record: quiet) == nil)
        #expect(Self.tip(ChecksState.none, record: nil, hasFix: true) == nil)
        let failed = RoundRecord(checks: .failed(["npm test"]))
        #expect(
            Self.tip(.blocked, record: failed, hasFix: true)
                == "Some checks couldn't run. A check failed on this fix.")
        #expect(
            Self.tip(.passed, record: failed, hasFix: true)
                == "A check failed on this fix, although the round said that they passed.")
        #expect(Self.tip(.passed, record: RoundRecord(checks: .passed(["a"])), hasFix: true) == nil)
        #expect(Self.tip(.passed, record: nil, hasFix: true) == nil)
    }
}
