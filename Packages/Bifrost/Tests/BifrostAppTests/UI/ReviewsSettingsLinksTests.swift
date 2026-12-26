import BifrostFoundation
import BifrostReviews
import BifrostSettings
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp

// What Settings > Pull requests shows of Reviews (docs/behaviour/reviews.md, "Settings > Pull
// requests"): the saved copies, and where Explain doesn't ask.
@MainActor
@Suite("what Settings shows of Reviews", .testTimeLimit)
struct ReviewsSettingsLinksTests {
    @Test func aSavedCopyShowsItsPullRequestAndWhy() throws {
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let folder = URL(filePath: "/saved/7-x/repo-a-7")
        let saved = SavedCopy(id: "7-x", pr: pr, reasons: [], folder: folder)
        let copy = SavedCopyRow(saved)
        #expect(copy.id == "7-x" && copy.title == "owner-a/repo-a#7" && copy.hasFolder)
        #expect(!copy.why.isEmpty && copy.why == saved.why && copy.shown == folder)
        // With only commits left, Show in Finder shows the clone that has them.
        let clone = URL(filePath: "/reviews/repos/owner-a/repo-a")
        let left = SavedCopyRow(
            SavedCopy(id: "7-y", pr: nil, reasons: [], folder: nil, clone: clone))
        #expect(left.title == "7-y" && left.shown == clone && !left.hasFolder)
    }

    // Remove takes the repository off for the card as well, as they share the store.
    @Test func removeTakesAlwaysBackInTheStore() throws {
        let first = try #require(RepoName("owner-a/repo-a"))
        let second = try #require(RepoName("owner-a/repo-b"))
        var choices = ExplainChoices()
        choices.always = [second, first]
        let kept = Recorder<ExplainChoices>()
        let store = ExplainStore(choices, keep: { kept.record($0) })
        let links = ExplainLinks(store)
        expectEqual(links.always(), [first, second])
        links.remove(first)
        #expect(store.choices.always == [second] && kept.values == [store.choices])
    }
}
