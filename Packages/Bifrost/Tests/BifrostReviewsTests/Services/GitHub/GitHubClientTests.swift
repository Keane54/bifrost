import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The poll of Reviews, with the GitHub of the tests: no gh and no network.

@MainActor
@Suite("the GitHub client", .testTimeLimit)
struct GitHubClientTests {
    @Test func thePollAsksOnceForBothLists() async throws {
        let github = FakeGitHub(answers: ["poll": .success(try FixtureFiles.data("poll-basic"))])
        let answer = try await GitHubClient(access: github).poll()
        expectEqual(github.calls, [.read("poll")])
        #expect(answer.toReview.count == 3 && answer.mine.count == 2)
    }

    @Test func thePollQueryIsAReadWithTheFourSearchesAndTheLimits() {
        let query = PollQuery.query
        #expect(query.isRead)
        expectEqual(
            query.variables,
            [
                "toReview": .string(
                    "is:pr is:open review-requested:@me -author:@me archived:false"),
                "mine": .string("is:pr is:open author:@me archived:false"),
                "reviewed": .string(
                    "is:pr is:open reviewed-by:@me -author:@me archived:false sort:updated-desc"),
                "closed": .string(
                    "is:pr is:closed reviewed-by:@me -author:@me archived:false sort:updated-desc"),
            ])
        // Each limit of the design is in the text.
        for part in [
            "first: 50", "reviews(last: 30)", "latestOpinionatedReviews(first: 20)",
            "reviewThreads(last: 20)", "comments(last: 10)", "comments(last: 30)",
            "contexts(first: 20)", "headRefName", "headRefOid", "REVIEW_REQUESTED_EVENT",
            "first: 30", "latestReviews(first: 20)", "commits(last: 20)",
        ] {
            #expect(query.text.contains(part), "\(part)")
        }
        // The searches are values, never text of the query.
        #expect(!query.text.contains("review-requested") && !query.text.contains("reviewed-by"))
    }

    @Test func aPartialAnswerKeepsItsDataAndItsErrors() async throws {
        let partial = try FixtureFiles.edited("poll-basic") {
            $0["errors"] = [["message": "Slow."]]
        }
        let github = FakeGitHub(answers: ["poll": .success(partial)])
        let answer = try await GitHubClient(access: github).poll()
        #expect(answer.errors == ["Slow."] && answer.mine.count == 2)
    }

    @Test func aLoggedOutGhGivesNotLoggedIn() async {
        let github = FakeGitHub(answers: ["poll": .failure(.notLoggedIn)])
        await #expect(throws: GitHubError.notLoggedIn) {
            try await GitHubClient(access: github).poll()
        }
    }

    @Test func anAnswerWithNoDataFailsThePoll() async {
        let github = FakeGitHub(answers: ["poll": .success(Data("[]".utf8))])
        await #expect(throws: GitHubError.badAnswer) {
            try await GitHubClient(access: github).poll()
        }
    }

    @Test func eachFaultGoesToTheLogOneTime() {
        let client = GitHubClient(access: FakeGitHub())
        let first: [WireFault] = [.jobID, .mergeable]
        expectEqual(client.newFaults(first), first)
        // The next poll or head read with the same faults logs nothing, and a new fault only.
        #expect(client.newFaults(first).isEmpty)
        expectEqual(client.newFaults([.baseRefOid, .mergeable]), [.baseRefOid])
        #expect(client.newFaults([]).isEmpty)
    }

    @Test func thePollSendsItsFaultsToTheLog() async throws {
        let odd = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { $0["mergeable"] = "SOMETIMES" }
        }
        let github = FakeGitHub(answers: ["poll": .success(odd)])
        let client = GitHubClient(access: github)
        _ = try await client.poll()
        expectEqual(client.loggedFaults, [.mergeable])
    }
}
