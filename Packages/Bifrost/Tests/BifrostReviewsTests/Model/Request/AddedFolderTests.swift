// The list of "Folders that rounds may read" (docs/behaviour/reviews.md, "What a round can read").
import Testing

@testable import BifrostReviews

@Suite("the folders the user lets rounds read")
struct AddedFolderTests {
    static let home = "/Users/me"

    static func entry(_ text: String, list: [String] = [], links: [String: String] = [:])
        -> Result<String, AddedFolder.Refusal>
    {
        AddedFolder.entry(text, list: list, home: home) { path in
            path.hasSuffix("gone") ? nil : links[path] ?? path
        }
    }

    // A folder of the home is kept with "~", however it's typed.
    @Test func aFolderJoinsTheList() throws {
        #expect(try Self.entry("/Users/me/.foo/").get() == "~/.foo")
        #expect(try Self.entry(" ~/.foo ").get() == "~/.foo")
        #expect(try Self.entry("/Volumes/work/sdk").get() == "/Volumes/work/sdk")
    }

    @Test(arguments: [
        ("foo", AddedFolder.notAPath), ("~", AddedFolder.tooWide),
        ("~/.config", AddedFolder.tooWide),
        ("~/.ssh", AddedFolder.secret), ("/Users/me/.aws/x", AddedFolder.secret),
        ("~/a*", AddedFolder.pattern), ("~/gone", AddedFolder.missing),
        ("~/.FOO", AddedFolder.copy), ("~/link", AddedFolder.secret),
    ])
    func aRefusedFolder(text: String, why: String) {
        let result = Self.entry(
            text, list: ["~/.foo"], links: ["/Users/me/link": "/Users/me/.ssh"])
        #expect(result == .failure(AddedFolder.Refusal(why)))
    }

    @Test func aFullListTakesNoMore() {
        let list = (1...AddedFolder.maxEntries).map { "~/f\($0)" }
        #expect(Self.entry("~/.foo", list: list) == .failure(AddedFolder.Refusal(AddedFolder.full)))
    }

    // An entry that somebody wrote into the settings file goes through the same rule.
    @Test func anEntryOfTheFile() {
        #expect(AddedFolder.clean("~/.foo/") == "~/.foo")
        for text in ["~", "~/.ssh", "~/Library", "foo", "/", "~/a[b]"] {
            #expect(AddedFolder.clean(text) == nil, "\(text)")
        }
    }
}
