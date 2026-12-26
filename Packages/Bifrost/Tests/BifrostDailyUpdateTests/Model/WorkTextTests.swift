import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// What's taken out of the texts that go to the writer (docs/behaviour/daily-update.md, "What's
// sent").
@Suite("the texts of the work", .testTimeLimit)
struct WorkTextTests {
    @Test(arguments: [
        ("feat(cart)!: keep the basket (SHOP-7) (#91)", "Keep the basket"),
        ("SHOP-7: Keep the basket", "Keep the basket"),
        ("[SHOP-7] Keep the basket", "Keep the basket"),
        ("Fix CartView.swift", "Fix a file"),
        ("Move src/cart/View.tsx to the shop", "Move a file to the shop"),
        ("Move the site to Next.js", "Move the site to Next.js"),
        ("Read UTF-8 names", "Read UTF-8 names"),
        ("Undo 1f443fe7d8", "Undo"),
        ("See https://example.com/a?b=c for more", "See for more"),
        ("Thanks @someone for the idea", "Thanks somebody for the idea"),
        ("Write to me@example.com", "Write to somebody"),
        ("Follow up on example/shop#12", "Follow up on"),
        ("Merge pay/retry-basket into the app", "Merge into the app"),
        ("Merge Pay/Retry-Basket into the app", "Merge into the app"),
        ("Keep pay/retry-baskets", "Keep pay/retry-baskets"),
        ("Stop `basket.clear()` on a retry", "Stop some code on a retry"),
        ("Rename `max_tries` in `src/cart.ts`", "Rename some code in a file"),
        ("Show `Undo` in the `Next.js` app on `2.1`", "Show Undo in the Next.js app on 2.1"),
        ("SHOP-7", "A change"),
    ])
    func aTitleIsClean(_ raw: String, _ clean: String) {
        expectEqual(Scrub.title(raw, names: ["pay/retry-basket"]), clean)
    }

    @Test func aSecretIsMasked() {
        let token = "ghp_" + String(repeating: "a1", count: 18)
        #expect(!Scrub.title("Use \(token) for now").contains(token))
    }

    @Test func whyComesFromTheRightPart() {
        let body = """
            <!-- Say why -->
            ## What

            Adds `voucherBalance` to the answer of `api/basket.ts`.

            ## Why

            The payment screen has to show what's left on a voucher,
            see [the plan](https://example.com/plan).

            ## Checks

            - [x] Tests added
            """
        expectEqual(
            Scrub.why(body),
            "The payment screen has to show what's left on a voucher, see the plan.")
        expectEqual(Scrub.why("Just a line.\n\n```swift\nlet a = 1\n```"), "Just a line.")
        // Code with no fence, and a list whose lines are only indented.
        expectEqual(
            Scrub.why("Try it again.\n\n    let a = pay()\n\n    pay(a)\n"), "Try it again.")
        expectEqual(Scrub.why("- One\n\n    - Two of `it`\n"), "One")
        expectEqual(Scrub.why("1. One\n    and more of it")?.hasSuffix("and more of it"), true)
        #expect(Scrub.why("## Test plan\n\nRun it.\n\n- [ ] Look") == nil)
        #expect(Scrub.why("") == nil)
        let long = String(repeating: "People lose their basket. ", count: 60)
        #expect((Scrub.why(long)?.count ?? 0) <= Scrub.maxWhy + 1)
    }
}

@Suite("what GitHub says", .testTimeLimit)
struct HubWorkTests {
    private let repos = ["example/shop", "example/gone"]

    private func answer(
        state: String = "MERGED", open: Int = 0, pulls: Int = 0, tag: String = "v1",
        published: String = "2026-11-17T18:00:00Z", now: String = "example/shop",
        mine: Int = 51, given: Int = 1
    ) -> String {
        """
        {"data":{"viewer":{"login":"me"},"mine":{"issueCount":\(mine),"nodes":[
        {"number":91,"title":"Keep the basket","url":"https://github.com/example/shop/pull/91",
        "body":"Why","state":"\(state)","isDraft":false,"createdAt":"2026-11-17T10:00:00Z",
        "mergedAt":"2026-11-17T16:00:00Z","headRefName":"basket","headRefOid":"h",
        "repository":{"nameWithOwner":"Example/Shop"},"mergeCommit":{"oid":"m"},
        "milestone":{"title":"Checkout","description":null,"openIssueCount":\(open),
        "closedIssueCount":6,"pullRequests":{"totalCount":\(pulls)}},
        "closingIssuesReferences":{"nodes":[{"number":4,"title":"Basket is lost",
        "url":"https://github.com/example/shop/issues/4",
        "repository":{"nameWithOwner":"example/shop"}}]},
        "latestOpinionatedReviews":{"nodes":[
        {"state":"APPROVED","submittedAt":"2026-11-17T15:00:00Z",
        "author":{"login":"a-bot","__typename":"Bot"},"commit":{"oid":"h"}},
        {"state":"APPROVED","submittedAt":"2026-11-17T15:30:00Z",
        "author":{"login":"her","__typename":"User"},"commit":{"oid":"h"}}]},
        "commits":{"nodes":[{"commit":{"oid":"c1","authors":{"nodes":[
        {"email":"me@example.com","user":{"login":"me"}},
        {"email":"noreply@example.com","user":null}]}}}]}},
        {"number":3,"title":"Another place","url":"https://github.com/other/x/pull/3",
        "state":"OPEN","headRefName":"b","headRefOid":"o",
        "repository":{"nameWithOwner":"other/x"}}]},
        "given":{"issueCount":\(given),"nodes":[{"number":12,"title":"Refunds",
        "url":"https://github.com/example/shop/pull/12",
        "repository":{"nameWithOwner":"example/shop"},
        "viewerLatestReview":{"state":"APPROVED","submittedAt":"2026-11-17T14:00:00Z"}}]},
        "r0":{"nameWithOwner":"\(now)","releases":{"nodes":[
        {"tagName":"v2","name":"2.0","publishedAt":"\(published)","isDraft":false,
        "isPrerelease":false},
        {"tagName":"\(tag)","name":"","publishedAt":"2026-06-01T18:00:00Z","isDraft":false,
        "isPrerelease":false},
        {"tagName":"v3-beta","name":"","publishedAt":"2026-11-17T19:00:00Z","isDraft":false,
        "isPrerelease":true}]}},"r1":null},"errors":[{"message":"Could not resolve"}]}
        """
    }

    @Test func theAnswerGivesThePullRequests() throws {
        let work = try #require(HubQuery.parse(answer(), repos: repos))
        // The one of a repository that isn't picked is dropped, whatever GitHub answers.
        expectEqual(work.prs.map(\.number), [91])
        let pr = try #require(work.prs.first)
        #expect(pr.repo == "example/shop" && pr.commits == ["c1"] && !pr.isShared)
        #expect(pr.reviews.count == 1 && pr.reviewed.state == .yes)
        #expect(pr.issues.map(\.title) == ["Basket is lost"] && pr.milestone?.name == "Checkout")
        #expect(work.given.map(\.verdict) == ["approved"] && work.isCut)
        // A beta is no release, and a repository GitHub didn't answer for says nothing.
        expectEqual(work.releases["example/shop"]?.map(\.name), ["2.0", "v1"])
        #expect(work.releases["example/gone"] == nil && work.missing == ["example/gone"])
        // One review too many is cut off as well.
        let cuts = [(50, 20), (50, 21), (51, 20)].map { mine, given in
            HubQuery.parse(answer(mine: mine, given: given), repos: repos)?.isCut
        }
        expectEqual(cuts, [false, true, true])
        #expect(HubQuery.parse(#"{"message":"Bad credentials"}"#, repos: repos) == nil)
    }

    @Test func theQueryNamesOnlyThePickedRepositories() throws {
        let body = HubQuery.body(repos: repos, since: day(1, 9))
        let fields = try JSONDecoder().decode(JSONValue.self, from: body).object
        let mine = try #require(fields?["variables"]?.object?["mine"]?.string)
        expectEqual(
            mine,
            "is:pr author:@me updated:>=2026-11-17T09:00:00Z sort:updated-desc "
                + "repo:example/shop repo:example/gone")
        expectEqual(fields?["query"]?.string?.lowercased().contains("mutation"), false)
    }

    // The last issue of a milestone closing is what the whole outcome rests on. One that's open, or
    // an open pull request, and it's never that.
    @Test func aMilestoneIsOnlyReachedWithNothingOpen() throws {
        func milestone(_ open: Int, _ pulls: Int) throws -> WorkMilestone {
            let work = try #require(
                HubQuery.parse(answer(open: open, pulls: pulls), repos: repos))
            return try #require(work.prs.first?.milestone)
        }
        try expectEqual(milestone(0, 0).progress, WorkProgress(done: 6, total: 6, left: []))
        for (open, pulls) in [(1, 0), (0, 1)] {
            let left = WorkProgress(done: 6, total: 7, left: nil)
            try expectEqual(milestone(open, pulls).progress, left)
        }
    }

    private func read(
        compare: String, tag: String = "v1", published: String = "2026-11-17T18:00:00Z"
    ) async throws -> (HubWork, [String]) {
        let text = answer(tag: tag, published: published)
        let fake = FakeRunner { command in
            command.arguments.contains("graphql")
                ? ExecResult(.exited(1), stdout: text, stderr: "gh: Could not resolve")
                : ExecResult(.exited(0), stdout: compare + "\n")
        }
        let gh = GHCommand(
            path: "gh", environment: [:], folder: URL(filePath: "/tmp"), runner: fake)
        let result = await WorkHub(gh: gh).read(
            repos: repos, since: day(1, 9), now: wednesday(9, 0), merges: [])
        let calls = fake.commands.dropFirst().compactMap { $0.arguments.dropFirst().first }
        return (try result.get(), calls)
    }

    // A search finds nothing under the name from before a rename, so GitHub is asked again under
    // the new one. The rest of Bifrost keeps the name of the remote.
    @Test func aRenamedRepositoryIsAskedForByItsNewName() async throws {
        let text = answer().replacing("Example/Shop", with: "Example/Store")
            .replacing(#""r0":{"nameWithOwner":"example/shop""#,
                with: #""r0":{"nameWithOwner":"example/store""#)
        let fake = FakeRunner(ExecResult(.exited(0), stdout: text))
        let gh = GHCommand(
            path: "gh", environment: [:], folder: URL(filePath: "/tmp"), runner: fake)
        let work = try await WorkHub(gh: gh).read(
            repos: repos, since: day(1, 9), now: wednesday(9, 0), merges: []
        ).get()
        let asked = fake.commands.compactMap(\.input).map { String(decoding: $0, as: UTF8.self) }
        expectEqual(asked.map { $0.contains("repo:example") }, [true, true])
        #expect(asked.last?.contains("store repo:") == true)
        #expect(work.prs.map(\.repo) == ["example/shop"] && work.missing == ["example/gone"])
    }

    // Published after the merge and without it, as with a release from an older branch.
    @Test func aReleaseHasToHoldTheMerge() async throws {
        let (with, calls) = try await read(compare: "ahead")
        #expect(with.released["m"]?.state == .yes && with.released["m"]?.source == "release 2.0")
        expectEqual(calls, ["repos/example/shop/compare/m...v2?per_page=1"])
        try await expectEqual(read(compare: "diverged").0.released["m"]?.state, .no)
        try await expectEqual(read(compare: "").0.released["m"]?.state, .unknown)
    }

    // A release of the API has the web's merges in its history and doesn't ship them.
    @Test func aReleaseOfAnotherPackageSaysNothing() async throws {
        let (work, calls) = try await read(compare: "ahead", tag: "api-v5")
        #expect((work.released["m"]?.state ?? .unknown) == .unknown && calls.isEmpty)
        let lines = ["v2.1", "2.1", "web-v2", "Web-v3.0", "@shop/api@1.2"].map {
            HubRelease(tag: $0, name: $0, at: day(1, 9)).line
        }
        expectEqual(lines, ["", "", "web", "web", "@shop/api"])
    }

    // No release since the merge is only a no where releases are still made.
    @Test func anOldReleaseIsNoNo() async throws {
        let recent = try await read(compare: "", published: "2026-11-01T18:00:00Z")
        expectEqual(recent.0.released["m"]?.state, .no)
        let old = try await read(compare: "", published: "2026-06-02T18:00:00Z")
        #expect(old.0.released["m"]?.state == .unknown && old.1.isEmpty)
    }
}

@Suite("what the board says", .testTimeLimit)
struct BoardWorkTests {
    private func check(_ json: String) -> Result<[BoardTicket], RunFailure> {
        let text = "\(BoardResult.begin)\n\(json)\n\(BoardResult.end)"
        return BoardResult.check(reply(text), server: "board")
    }

    private func ticket(_ more: String) -> String {
        #"{"version":1,"tickets":[{"id":"SHOP-7","title":"Pay again","mine":true\#(more)}]}"#
    }

    @Test func aTicketGivesItsFacts() throws {
        let json = ticket(
            #","why":"People start again, see SHOP-3","state":"In progress","#
                + #""criteria":{"done":2,"total":3,"left":["Try twice"]},"#
                + #""milestone":{"name":"Checkout","done":7,"total":7},"#
                + #""changedAt":"2026-11-17T16:10:00Z","blockedBy":null"#)
        let found = try #require(try check(json).get().first)
        #expect(found.why == "People start again, see" && found.blockedBy == nil)
        expectEqual(found.criteria, WorkProgress(done: 2, total: 3, left: ["Try twice"]))
        // Everything's done, so nothing is left, and that's certain.
        expectEqual(found.milestone?.progress, WorkProgress(done: 7, total: 7, left: []))
    }

    // "Nothing left" would let a sentence say that it was the last piece.
    @Test func anEmptyListWithOpenPartsIsNotNothingLeft() throws {
        let json = ticket(#","criteria":{"done":2,"total":3,"left":[]}"#)
        #expect(try check(json).get().first?.criteria?.left == nil)
    }

    @Test(arguments: [
        #","draft":"Post this""#, #","url":"javascript:alert(1)""#, #","state":5"#,
        #","criteria":{"done":4,"total":3}"#, #","changedAt":"yesterday""#,
        #","milestone":{"why":"No name"}"#,
    ])
    func anythingElseFails(_ more: String) {
        expectEqual(check(ticket(more)), .failure(.badResult))
    }

    @Test func aFailureHasItsReason() {
        expectEqual(check(#"{"version":1,"failure":"no-user"}"#), .failure(.noUser))
        expectEqual(
            check(#"{"version":1,"failure":"source-unavailable"}"#),
            .failure(.sourceUnavailable(server: "board", status: nil)))
    }
}
