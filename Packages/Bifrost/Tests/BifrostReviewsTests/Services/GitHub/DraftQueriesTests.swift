// The reads of the Approve button and of the Review panel (docs/behaviour/reviews.md, "Approve"
// and "The Review panel") on FakeGitHub: each is a read, and the draft read pages through the
// comments up to its limit. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the reads of the panels", .testTimeLimit)
struct DraftQueriesTests {
    // Both texts are reads with each value in a variable, and the fresh read gives the PR.
    @Test func theFreshReadIsARead() async throws {
        let pr = try ReviewData.pr()
        let github = FakeGitHub(answers: [
            DraftQueries.freshName: .success(
                DraftAnswers.fresh(pr, head: try ReviewData.commit(), ci: "PENDING"))
        ])
        let fresh = try await DraftQueries.fresh(
            pr, viewer: Rows.viewer, on: GitHubClient(access: github))
        #expect(fresh.key == pr && fresh.checks.verdict == .running && fresh.pending == nil)
        expectEqual(github.calls, [.read(DraftQueries.freshName)])
        // It asks for the list too, as GitHub can give a pass while a check still runs.
        #expect(DraftQueries.freshText.contains("contexts(first: 100)"))
        // Only an approval asks for the target's newest commit, and the branch itself has it.
        #expect(DraftQueries.approvalText.contains("baseRef { target { oid } }"))
        #expect(!DraftQueries.approvalText.contains("baseRefOid") && fresh.tip == nil)
        #expect(!DraftQueries.freshText.contains("baseRef {"))
        for text in [DraftQueries.freshText, DraftQueries.approvalText] {
            #expect(GitHubQuery(name: "q", text: text, variables: [:]).isRead)
            #expect(!text.contains(pr.repo.owner) && !text.contains(Rows.viewer))
        }
    }
}
