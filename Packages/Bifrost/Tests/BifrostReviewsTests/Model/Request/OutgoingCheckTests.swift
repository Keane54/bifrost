// The last look at what a round sends without the user seeing it (docs/behaviour/reviews.md, "The
// check on what goes out").
import Testing

@testable import BifrostReviews

@Suite("the check on what goes out")
struct OutgoingCheckTests {
    static let token = "ghp_" + String(repeating: "a", count: 36)
    static let check = OutgoingCheck(
        environment: ["DEPLOY_KEY": "made-up-value", "SHORT_KEY": "abc", "EDITOR": "some-editor"],
        homes: ["/Users/me", "/private/Users/me"])

    @Test(arguments: [
        ("It's \(token).", OutgoingCheck.Hit.token), ("Set it to made-up-value", .variable),
        ("See /Users/me/notes.txt", .homePath), ("in /Users/me", .homePath),
        ("(/private/Users/me)", .homePath),
    ])
    func aHit(text: String, hit: OutgoingCheck.Hit) {
        #expect(Self.check.hit(text) == hit)
    }

    // An ordinary text, a value too short to tell from a word, and somebody else's folder.
    @Test(arguments: [
        "The limit is checked in src/a.swift.", "abc", "use some-editor", "/Users/meg/a",
        "DEPLOY_KEY is needed", "~/.zshrc",
    ])
    func noHit(text: String) {
        #expect(Self.check.hit(text) == nil)
    }

    // Only the lines that a patch adds count, with the name of a new file.
    @Test func onlyTheAddedLinesOfAPatch() {
        let start = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,2 +1,2 @@\n"
        #expect(Self.check.hit(patch: start + " \(Self.token)\n-\(Self.token)\n+fine\n") == nil)
        #expect(Self.check.hit(patch: start + "+let a = \"\(Self.token)\"\n") == .token)
        #expect(Self.check.hit(patch: "+++ b/\(Self.token).txt\n") == .token)
    }

    // Nobody has looked at the lines that git couldn't give, so they count as a hit.
    @Test func linesThatGitCouldNotRead() {
        #expect(Self.check.hit(read: nil) == .unread)
        #expect(Self.check.hit(read: "+fine\n") == nil)
        #expect(Self.check.hit(read: "+\(Self.token)\n") == .token)
    }

    // A line of a merge counts only when neither side had it.
    @Test func onlyTheLinesThatNeitherSideHad() {
        let start = "diff --cc src/a.swift\nindex 1,2..3\n--- a/src/a.swift\n+++ b/src/a.swift\n"
        for line in ["+ \(Self.token)", " +\(Self.token)", "  \(Self.token)", "--\(Self.token)"] {
            #expect(Self.check.hit(merge: start + line + "\n") == nil, "\(line)")
        }
        let found = Self.check.hit(merge: start + "++\(Self.token)\n")
        #expect(found?.hit == .token && found?.path == "src/a.swift")
    }
}
