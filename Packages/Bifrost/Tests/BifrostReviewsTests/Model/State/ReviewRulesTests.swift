// The rules of each repository: what's in state.json, what a text turns into, and a repository that
// gets another name (docs/behaviour/reviews.md, "Rules").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the rules of a repository", .testTimeLimit)
struct ReviewRulesTests {
    private func repo(_ text: String) throws -> RepoName { try #require(RepoName(text)) }

    private func rule(_ id: String, _ text: String = "Fixtures can be long.") -> ReviewRule {
        ReviewRule(id: id, text: text, finding: "one-0", title: "The fixture is long", number: 7)
    }

    private func rules(_ all: [String: [String]]) throws -> ReviewRules {
        var rules = ReviewRules()
        for (name, ids) in all {
            for id in ids { rules.add(rule(id), to: try repo(name)) }
        }
        return rules
    }

    // Each repository has its own, and GitHub doesn't tell upper from lower case.
    @Test func theyAreInTheStateFile() throws {
        var state = ReviewsState()
        state.rules = try rules(["Owner-A/Repo-A": ["r-1", "r-2"], "Owner-A/Repo-B": ["r-3"]])
        state.rules.seen(try repo("Owner-A/Repo-A"), as: 5)
        var dropped = DroppedFields()
        let read = ReviewsState(stored: state.stored, dropped: &dropped)
        #expect(read.rules == state.rules && dropped.names.isEmpty)
        expectEqual(read.rules[try repo("owner-a/repo-a")].map(\.id), ["r-1", "r-2"])
        // The file of somebody without any gains nothing.
        #expect(ReviewsState().stored.object?["rules"] == nil)
    }

    // A text that's pasted in can have anything in it, and the agent reads it as one rule.
    @Test func aRuleIsOneLineOfWhatYouSee() {
        expectEqual(
            ReviewRule.clean("  Fixtures\r\n\tcan be \"long\".\u{2028}"),
            "Fixtures can be \"long\".")
        expectEqual(ReviewRule.clean("a\u{202E}b\u{7}\u{200B}c"), "abc")
        #expect(ReviewRule.clean(" \n\u{200B}") == nil)
        let long = ReviewRule.clean(String(repeating: "word ", count: 90))
        #expect((190...200).contains(long?.count ?? 0))
    }

    @Test func aRepositoryHasThirtyAtMost() throws {
        let repo = try repo("Owner-A/Repo-A")
        var rules = try rules(["Owner-A/Repo-A": (0..<30).map { "r-\($0)" }])
        rules.add(rule("more"), to: repo)
        #expect(rules[repo].count == 30 && !rules[repo].contains { $0.id == "more" })
        rules.delete("r-3", in: repo)
        rules.edit("r-4", " Mine. ", in: repo)
        // Nothing isn't a rule, so the old text stays.
        rules.edit("r-5", " ", in: repo)
        rules.add(rule("back"), to: repo, at: 3)
        expectEqual(rules[repo][2...5].map(\.id), ["r-2", "back", "r-4", "r-5"])
        expectEqual(rules[repo][4...5].map(\.text), ["Mine.", "Fixtures can be long."])
    }

    // They come along, with one you made before Bifrost had read the new name's number.
    @Test func aRenamedRepositoryKeepsItsRules() throws {
        let (old, new) = (try repo("Owner-A/Old"), try repo("Owner-A/New"))
        var rules = try rules(["Owner-A/Old": ["r-1"]])
        rules.seen(old, as: 5)
        rules.add(rule("r-2"), to: new)
        rules.seen(new, as: 5)
        #expect(rules[new].map(\.id) == ["r-1", "r-2"] && rules[old].isEmpty)
    }

    // Somebody made another repository under the old name. The rules wait for their own one.
    @Test func anotherRepositoryWithTheNameGetsNone() throws {
        let (old, new) = (try repo("Owner-A/Old"), try repo("Owner-A/New"))
        var rules = try rules(["Owner-A/Old": ["r-1"]])
        rules.seen(old, as: 5)
        rules.seen(old, as: 6)
        #expect(rules[old].isEmpty)
        rules.add(rule("r-2"), to: old)
        rules.seen(new, as: 5)
        rules.seen(old, as: 6)
        #expect(rules[new].map(\.id) == ["r-1"] && rules[old].map(\.id) == ["r-2"])
    }
}
