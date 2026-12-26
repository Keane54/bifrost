import BifrostTestSupport
import Testing

@testable import BifrostFoundation

// The ignore list of Reviews (docs/behaviour/reviews.md, "The rows"): owner/repo or owner/*.

private func entries(_ texts: String...) throws -> [IgnoreEntry] {
    try texts.map { try #require(IgnoreEntry($0)) }
}

@Suite("the ignore list", .testTimeLimit)
struct IgnoreRuleTests {
    @Test func anEntryMatchesInAnyCaseAndOnlyWholeNames() throws {
        #expect(try IgnoreRule.matches(entries("owner-a/*"), #require(RepoName("OWNER-A/x"))))
        #expect(try !IgnoreRule.matches(entries("owner-a/x"), #require(RepoName("owner-a/xy"))))
        #expect(try !IgnoreRule.matches(entries("owner-a/*"), #require(RepoName("owner-ab/x"))))
        #expect(try !IgnoreRule.matches([], #require(RepoName("owner-a/x"))))
    }

    @Test func anEntryKeepsItsCleanForm() {
        expectEqual(IgnoreEntry(" Acme/API ")?.text, "acme/api")
        expectEqual(IgnoreEntry("ACME/*")?.text, "acme/*")
        expectEqual(IgnoreEntry("\tteam/tools\n")?.text, "team/tools")
        #expect(IgnoreEntry(String(repeating: "a", count: 39) + "/r") != nil)
        #expect(IgnoreEntry("o/" + String(repeating: "r", count: 100)) != nil)
        expectEqual(IgnoreEntry("acme/API"), IgnoreEntry("acme/api"))
        for bad in [
            "bad", "a/b/c", "-acme/x", "acme/", "/x", "*/x", "ac me/x", "acme/x y",
            String(repeating: "a", count: 40) + "/r", "o/" + String(repeating: "r", count: 101),
            "o/**", "a.b/x", "\u{E9}/x", "a/\nb", "",
        ] {
            #expect(IgnoreEntry(bad) == nil, "\(bad)")
        }
    }

    @Test func theIgnoreRuleRefusesABadEntryWithItsReason() throws {
        #expect(IgnoreRule.refusal("owner-a/repo-a") == nil)
        expectEqual(IgnoreRule.refusal("owner-a"), "Use owner/repo or owner/*.")
        expectEqual(IgnoreRule.refusal("owner-a/repo/x"), "Use owner/repo or owner/*.")
        let list = try entries("owner-a/repo-a")
        expectEqual(
            IgnoreRule.refusal(" OWNER-A/Repo-A", list: list),
            "That repository is already in the list.")
        let full = try (0..<50).map { try #require(IgnoreEntry("owner-a/r\($0)")) }
        expectEqual(IgnoreRule.refusal("owner-b/*", list: full), "You can keep up to 50 entries.")
        #expect(IgnoreRule.refusal("owner-b/*", list: Array(full.prefix(49))) == nil)
    }
}
