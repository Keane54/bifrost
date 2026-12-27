// The full read of a PR of the user before a request round (docs/behaviour/reviews.md, "Request
// rounds"): the pages of each list, the later comments of a long thread, and the limits of the
// pages and of the calls. The pages come from Fixtures/ or from the test; no test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A GitHub of the test that answers each read with the next of its pages, or with answer, and
// records each query.
@MainActor
private final class AnsweringGitHub: GitHubAccess {
    private var pages: [String: [Data]] = [:]
    private let answer: @MainActor (GitHubQuery) throws(GitHubError) -> Data
    private(set) var queries: [GitHubQuery] = []

    init(_ answer: @escaping @MainActor (GitHubQuery) throws(GitHubError) -> Data) {
        self.answer = answer
    }

    // The pages of each read in order.
    init(pages: [String: [Data]]) {
        self.pages = pages
        answer = { query throws(GitHubError) in throw .refused("No page for \(query.name).") }
    }

    @MainActor func read(_ query: GitHubQuery) async throws(GitHubError) -> Data {
        guard query.isRead else { throw .notSent }
        queries.append(query)
        if var list = pages[query.name], !list.isEmpty {
            let page = list.removeFirst()
            pages[query.name] = list
            return page
        }
        return try answer(query)
    }

    @MainActor func write(_ write: GitHubWrite) async throws(GitHubError) -> Data {
        throw .notSent
    }

    @MainActor func fetch(_ read: GitHubRead) async throws(GitHubError) -> Data {
        throw .refused("No fetch in this test.")
    }

    func names() -> [String] { queries.map(\.name) }
}

// The answer of one page of a list of the PR, with nodes and a cursor.
private func page(_ list: String, nodes: [JSONValue], next: String?) -> Data {
    ReviewData.json([
        "data": [
            "repository": [
                "pullRequest": [
                    list: [
                        "nodes": .array(nodes),
                        "pageInfo": ["hasNextPage": .bool(next != nil), "endCursor": .text(next)],
                    ]
                ]
            ]
        ]
    ])
}

// The first answer, which has the first page of each list.
private func first(_ pages: Data...) throws -> Data {
    try WritesData.together(pages.map { .success($0) }).get()
}

// A thread with one comment, whose comments have a next page when more is true.
private func thread(_ id: String, more: Bool) -> JSONValue {
    [
        "id": .string(id), "isResolved": false, "isOutdated": false, "path": "a.txt", "line": 1,
        "viewerCanReply": true,
        "comments": [
            "nodes": [
                [
                    "id": .string(id + "c"), "databaseId": 1, "author": ["login": "user-a"],
                    "authorAssociation": "MEMBER", "body": "Fix this.",
                    "createdAt": "2026-11-11T09:00:00Z",
                ]
            ],
            "pageInfo": ["hasNextPage": .bool(more), "endCursor": more ? "C1" : .null],
        ],
    ]
}

@MainActor
@Suite("the full read of a request round", .testTimeLimit)
struct RequestQueriesTests {
    // The first call has the PR fields with the first page of the reviews, the threads and the PR
    // comments, so most PRs need no other. Then come the later pages of each list and the later
    // comments of a long thread. Each value goes in a variable.
    @Test func theFullReadReadsEveryPage() async throws {
        let github = AnsweringGitHub(pages: [
            RequestQueries.contextName: [
                try first(
                    FixtureFiles.data("request-context-1"), FixtureFiles.data("request-threads-1"),
                    FixtureFiles.data("request-comments-1"))
            ],
            RequestQueries.threadsName: [try FixtureFiles.data("request-threads-2")],
            RequestQueries.threadCommentsName: [try FixtureFiles.data("thread-comments-1")],
        ])
        let pr = try ReviewData.pr("owner-a/repo-a#9")
        let full = try await RequestQueries.full(pr, client: GitHubClient(access: github))
        expectEqual(
            github.names(),
            [
                RequestQueries.contextName, RequestQueries.threadsName,
                RequestQueries.threadCommentsName,
            ])
        expectEqual(github.queries[0].variables["head"], .bool(true))
        expectEqual(github.queries[0].variables["number"], .int(9))
        expectEqual(github.queries[1].variables["after"], .string("THREADS_1"))
        let long: [String: GraphQLValue] = ["id": .string("PRRT_long1"), "after": .string("LONG_1")]
        expectEqual(github.queries[2].variables, long)
        #expect(full.key == pr && full.id?.text == "PR_kwDOowner-a9" && full.state == .open)
        #expect(full.author == "user-d" && !full.isCrossRepository && full.defaultBranch == "main")
        expectEqual(full.headSHA.hex, String(repeating: "b", count: 40))
        expectEqual(full.baseSHA?.hex, String(repeating: "a", count: 40))
        expectEqual(full.updatedAt, (try Date("2026-11-12T10:00:00Z", strategy: .iso8601)))
        expectEqual(full.reviews.map(\.id.text), ["PRR_copilot1", "PRR_user-a1"])
        expectEqual(full.firstCopilotReview?.text, "PRR_copilot1")
        expectEqual(
            full.decisions,
            [
                FullPR.Decision(
                    login: "user-a", userID: try ReviewData.node("U_kgDOuser-a"), isBot: false,
                    state: .changesRequested)
            ])
        #expect(full.requested == ["user-c"] && !full.viewerPending)
        expectEqual(
            full.threads.map(\.thread.id.text),
            [
                "PRRT_user-a1", "PRRT_copilot1", "PRRT_old1", "PRRT_long1",
            ])
        #expect(full.threads[0].diffHunk.hasPrefix("@@ -10,3 +10,4 @@"))
        #expect(full.threads[0].side == .right && full.threads[0].viewerCanResolve)
        expectEqual(
            full.threads[0].place,
            FindingPlace(path: "src/limit.ts", line: 12, side: .right, startLine: 10))
        // GitHub left it out here, so nobody guesses.
        #expect(full.threads[1].side == nil && !full.threads[1].viewerCanResolve)
        expectEqual(full.threads[0].thread.reviewID?.text, "PRR_user-a1")
        #expect(full.threads[2].isOutdated && full.threads[2].thread.line == nil)
        let longComments = full.threads[3].thread.comments
        #expect(longComments.count == 52 && longComments.last?.id.text == "PRRC_long52")
        expectEqual(full.comments.map(\.id.text), ["IC_member1", "IC_none1"])
        #expect(full.comments[1].author.association == .none)
        #expect(!full.truncated)
        // The times and the request of an item, for the questions of a round.
        expectEqual(full.times(of: try ReviewData.node("PRRT_user-a1")).count, 2)
        expectEqual(full.request(of: try ReviewData.node("PRR_user-a1"))?.inThread, false)
        #expect(full.request(of: try ReviewData.node("IC_gone")) == nil)
    }

    // The full read has when a thread's comment, a PR comment and a review were last edited, and
    // the round has read them as of then. The small read before a write doesn't ask.
    @Test func theFullReadHasTheTimeOfAnEdit() async throws {
        let edited = "2026-11-12T09:30:00Z"
        func edit(_ name: String, _ list: String, _ change: (inout [String: Any]) -> Void) throws
            -> Data
        {
            try FixtureFiles.edited(name) { root in
                var data = root["data"] as? [String: Any] ?? [:]
                var repository = data["repository"] as? [String: Any] ?? [:]
                var pull = repository["pullRequest"] as? [String: Any] ?? [:]
                var page = pull[list] as? [String: Any] ?? [:]
                var nodes = page["nodes"] as? [[String: Any]] ?? []
                for index in nodes.indices { change(&nodes[index]) }
                page["nodes"] = nodes
                pull[list] = page
                repository["pullRequest"] = pull
                data["repository"] = repository
                root["data"] = data
            }
        }
        let github = AnsweringGitHub(pages: [
            RequestQueries.contextName: [
                try first(
                    edit("request-context-1", "reviews") { $0["lastEditedAt"] = edited },
                    edit("request-threads-1", "reviewThreads") { thread in
                        var comments = thread["comments"] as? [String: Any] ?? [:]
                        var nodes = comments["nodes"] as? [[String: Any]] ?? []
                        if !nodes.isEmpty { nodes[0]["lastEditedAt"] = edited }
                        comments["nodes"] = nodes
                        thread["comments"] = comments
                    },
                    edit("request-comments-1", "comments") { $0["lastEditedAt"] = edited })
            ],
            RequestQueries.threadsName: [try FixtureFiles.data("request-threads-2")],
            RequestQueries.threadCommentsName: [try FixtureFiles.data("thread-comments-1")],
        ])
        let full = try await RequestQueries.full(
            try ReviewData.pr("owner-a/repo-a#9"), client: GitHubClient(access: github))
        let time = try Date(edited, strategy: .iso8601)
        for id in ["PRRT_user-a1", "PRR_user-a1", "IC_member1"] {
            expectEqual(full.times(of: try ReviewData.node(id)).first, time)
        }
        for text in [
            RequestQueries.contextText, RequestQueries.threadsText,
            RequestQueries.threadCommentsText, RequestQueries.commentsText,
        ] {
            #expect(text.contains("lastEditedAt"))
        }
        #expect(!RequestQueries.stateInThreadText.contains("lastEditedAt"))
    }

    // A list stops after 10 pages, and a list with more items but no cursor stops too: either
    // way the read is cut. The first page came with the first call.
    @Test func aListOfMoreThanTenPagesIsCut() async throws {
        let context = try FixtureFiles.data("request-context-1")
        let comments = page("comments", nodes: [], next: nil)
        let threads = page("reviewThreads", nodes: [thread("PRRT_x", more: false)], next: "N")
        let all = try first(context, threads, comments)
        let endless = AnsweringGitHub { query throws(GitHubError) in
            query.name == RequestQueries.contextName ? all : threads
        }
        let pr = try ReviewData.pr("owner-a/repo-a#9")
        let full = try await RequestQueries.full(pr, client: GitHubClient(access: endless))
        let more = Array(repeating: RequestQueries.threadsName, count: 9)
        expectEqual(endless.names(), [RequestQueries.contextName] + more)
        #expect(full.truncated && full.threads.count == 10)
        let noCursor = try first(
            context, page("reviewThreads", nodes: [], next: nil),
            ReviewData.json([
                "data": [
                    "repository": [
                        "pullRequest": [
                            "comments": ["nodes": [], "pageInfo": ["hasNextPage": true]]
                        ]
                    ]
                ]
            ]))
        let github = AnsweringGitHub { _ throws(GitHubError) in noCursor }
        let cut = try await RequestQueries.full(pr, client: GitHubClient(access: github))
        #expect(cut.truncated && github.queries.count == 1)
    }

    // More than a hundred people decided something, and that's still so once the later reviews are
    // there.
    @Test func aCutListOfThePRStaysCutWithMoreReviews() async throws {
        let reviews = page("reviews", nodes: [], next: "R1")
        let decisions = ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "latestOpinionatedReviews": [
                            "nodes": [], "pageInfo": ["hasNextPage": true],
                        ]
                    ]
                ]
            ]
        ])
        let github = AnsweringGitHub(pages: [
            RequestQueries.contextName: [
                try first(
                    FixtureFiles.data("request-context-1"), reviews, decisions,
                    page("reviewThreads", nodes: [], next: nil),
                    page("comments", nodes: [], next: nil)),
                page("reviews", nodes: [], next: nil),
            ]
        ])
        let full = try await RequestQueries.full(
            try ReviewData.pr("owner-a/repo-a#9"), client: GitHubClient(access: github))
        #expect(full.truncated && github.queries.count == 2)
        expectEqual(github.queries[1].variables["head"], .bool(false))
        expectEqual(github.queries[1].variables["after"], .string("R1"))
    }

    // A list that's missing, or has an entry or its page info missing, isn't a short list. Taken
    // for one, a conversation would look deleted and a write would go on the strength of it.
    @Test(arguments: WritesData.Lacking.allCases)
    func aPageWithAPartMissingIsABadAnswer(_ lacking: WritesData.Lacking) async throws {
        let github = WritesData.github(head: try ReviewData.commit(), threads: [])
        github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1")], lacking: lacking))
        await #expect(throws: GitHubError.badAnswer) {
            _ = try await RequestQueries.full(
                try ReviewData.pr(), client: GitHubClient(access: github))
        }
    }

    // The same for the first page: the reviews, the decisions, the people asked, the user's draft
    // and whether the PR comes from a fork.
    @Test(arguments: [
        "reviews", "latestOpinionatedReviews", "reviewRequests", "pending", "isCrossRepository",
        "comments",
    ])
    func aMissingListOfThePRIsABadAnswer(_ key: String) async throws {
        let github = WritesData.github(head: try ReviewData.commit(), threads: [])
        let name = key == "comments" ? RequestQueries.commentsName : RequestQueries.contextName
        let whole = try #require(github.answers[name]).get()
        let text = String(decoding: whole, as: UTF8.self)
        #expect(text.contains("\"\(key)\""))
        github.answers[name] = .success(
            Data(text.replacingOccurrences(of: "\"\(key)\"", with: "\"gone\"").utf8))
        await #expect(throws: GitHubError.badAnswer) {
            _ = try await RequestQueries.full(
                try ReviewData.pr(), client: GitHubClient(access: github))
        }
    }

    // The long threads share what is left of 200 calls after the main lists, so a busy PR costs
    // at most 200 calls, and the read is cut.
    @Test func oneReadMakesAtMost200Calls() async throws {
        let all = try first(
            FixtureFiles.data("request-context-1"),
            page(
                "reviewThreads", nodes: (0..<50).map { thread("PRRT_\($0)", more: true) },
                next: nil),
            page("comments", nodes: [], next: nil))
        let more = ReviewData.json([
            "data": [
                "node": [
                    "comments": [
                        "nodes": [], "pageInfo": ["hasNextPage": true, "endCursor": "C2"],
                    ]
                ]
            ]
        ])
        let github = AnsweringGitHub { query throws(GitHubError) in
            query.name == RequestQueries.contextName ? all : more
        }
        let full = try await RequestQueries.full(
            try ReviewData.pr("owner-a/repo-a#9"), client: GitHubClient(access: github))
        expectEqual(github.queries.count, RequestQueries.maxCalls)
        #expect(full.truncated && full.threads.count == 50)
    }

    // An answer with errors fails also when it has data, and a first page with no head commit is
    // a bad answer.
    @Test func aBadAnswerFailsTheRead() async throws {
        let pr = try ReviewData.pr("owner-a/repo-a#9")
        let errors = AnsweringGitHub { _ throws(GitHubError) in
            ReviewData.json([
                "data": ["repository": ["pullRequest": ["state": "OPEN"]]],
                "errors": [["message": "Something went wrong."]],
            ])
        }
        await #expect(throws: GitHubError.refused("Something went wrong.")) {
            _ = try await RequestQueries.full(pr, client: GitHubClient(access: errors))
        }
        let noHead = AnsweringGitHub { _ throws(GitHubError) in
            ReviewData.json(["data": ["repository": ["pullRequest": ["state": "OPEN"]]]])
        }
        await #expect(throws: GitHubError.badAnswer) {
            _ = try await RequestQueries.full(pr, client: GitHubClient(access: noHead))
        }
    }

    // The state read for a PR that the search leaves out: only NOT_FOUND with a null PR or a null
    // repository says that the PR is gone.
    @Test func theStateReadTellsNotFoundFromARefusal() async throws {
        let pr = try ReviewData.pr("owner-a/repo-a#9")
        func read(_ answer: JSONValue) async throws -> PRLifecycle? {
            let github = AnsweringGitHub { _ throws(GitHubError) in ReviewData.json(answer) }
            return try await RequestQueries.stateOrGone(pr, client: GitHubClient(access: github))
        }
        let missing: JSONValue = [["type": "NOT_FOUND", "message": "Could not resolve."]]
        let noPR: JSONValue = ["repository": ["pullRequest": .null]]
        #expect(try await read(["data": noPR, "errors": missing]) == nil)
        #expect(try await read(["data": ["repository": .null], "errors": missing]) == nil)
        try await expectEqual(
            read(["data": ["repository": ["pullRequest": ["state": "MERGED"]]]]),
            .merged)
    }

    // A refusal that comes with data (SAML single sign-on, a rate limit) or an answer with no
    // state is a bad answer, so the PR keeps its work.
    @Test(arguments: ["forbidden", "rateLimited", "noState"])
    func aRefusalIsNotNotFound(_ kind: String) async throws {
        let pr = try ReviewData.pr("owner-a/repo-a#9")
        let answer: JSONValue
        switch kind {
        case "forbidden":
            answer = [
                "data": ["repository": .null],
                "errors": [["type": "FORBIDDEN", "message": "Resource protected by SAML."]],
            ]
        case "rateLimited":
            answer = [
                "data": ["repository": ["pullRequest": .null]],
                "errors": [["type": "RATE_LIMITED", "message": "API rate limit exceeded."]],
            ]
        default:
            answer = [
                "data": ["repository": ["pullRequest": [:]]],
                "errors": [["type": "NOT_FOUND", "message": "Could not resolve."]],
            ]
        }
        let github = AnsweringGitHub { _ throws(GitHubError) in ReviewData.json(answer) }
        await #expect(throws: GitHubError.badAnswer) {
            _ = try await RequestQueries.stateOrGone(pr, client: GitHubClient(access: github))
        }
    }
}
