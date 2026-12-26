// The last look at what a round sends without the user seeing it (docs/behaviour/reviews.md, "The
// check on what goes out").
import BifrostTestSupport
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
        expectEqual(Self.check.hit(text), hit)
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
        expectEqual(Self.check.hit(patch: start + "+let a = \"\(Self.token)\"\n"), .token)
        expectEqual(Self.check.hit(patch: "+++ b/\(Self.token).txt\n"), .token)
    }

    // In a file with Windows line endings, an added line counts behind one that was there already,
    // and so does one that starts with a combining mark.
    @Test func windowsLineEndingsHideNothing() {
        let start = "--- a/a\n+++ b/a\n@@ -1,2 +1,3 @@\n let a = 1\r\n"
        for (line, hit) in [
            ("let b = \"\(Self.token)\"", OutgoingCheck.Hit.token), ("made-up-value", .variable),
            ("/Users/me/a", .homePath), ("\u{301}\(Self.token)", .token),
        ] {
            expectEqual(Self.check.hit(patch: start + "+\(line)\r\n let c = 3\r\n"), hit)
        }
        #expect(Self.check.hit(patch: start + "-\(Self.token)\r\n+fine\r\n") == nil)
        let merge = "diff --cc a.txt\n--- a/a.txt\n+++ b/a.txt\n@@@ -1,1 -1,1 +1,2 @@@\n  same\r\n"
        let found = Self.check.hit(merge: merge + "++\(Self.token)\r\n")
        #expect(found?.hit == .token && found?.path == "a.txt")
    }

    // Nobody has looked at the lines that git couldn't give, so they count as a hit.
    @Test func linesThatGitCouldNotRead() {
        expectEqual(Self.check.hit(read: nil), .unread)
        #expect(Self.check.hit(read: "+fine\n") == nil)
        expectEqual(Self.check.hit(read: "+\(Self.token)\n"), .token)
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

    // The file is the one with the hit, not the last of the merge: also for a key, which runs over
    // several lines, and for a line that starts with a plus of its own.
    @Test(arguments: [
        ["-----BEGIN" + " PRIVATE KEY-----", "bWFkZSB1cA==", "-----END" + " PRIVATE KEY-----"],
        ["+ \(token)"],
    ])
    func theFileWithTheHitIsNamed(lines: [String]) {
        func file(_ name: String, _ lines: [String]) -> String {
            "diff --cc \(name)\nindex 1,2..3\n--- a/\(name)\n+++ b/\(name)\n"
                + "@@@ -1,1 -1,1 +1,4 @@@\n" + lines.map { "++\($0)\n" }.joined()
        }
        let patch = file("a.txt", ["fine"]) + file("b.txt", lines) + file("c.txt", ["fine"])
        let found = Self.check.hit(merge: patch)
        #expect(found?.hit == .token && found?.path == "b.txt")
    }
}
