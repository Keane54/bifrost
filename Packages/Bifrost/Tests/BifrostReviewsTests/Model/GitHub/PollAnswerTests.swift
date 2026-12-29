import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The read of a poll answer, with the sample answers of Fixtures/.

private func decoded(_ data: Data) throws -> PollAnswer {
    try PollAnswer.decode(data).get()
}

private func pull(_ list: [PullRequest], _ number: Int) throws -> PullRequest {
    try #require(list.first { $0.key.number == number })
}

private func time(_ text: String) throws -> Date {
    try Date(text, strategy: .iso8601)
}

// A change of the newest commit of the PR with this number in a list of a poll answer.
private func editCommit(
    _ root: inout [String: Any], list: String, number: Int,
    _ change: (inout [String: Any]) -> Void
) {
    editPR(&root, list: list, number: number) { node in
        var commits = node["commits"] as? [String: Any] ?? [:]
        var items = commits["nodes"] as? [[String: Any]] ?? []
        var commit = items[0]["commit"] as? [String: Any] ?? [:]
        change(&commit)
        items[0]["commit"] = commit
        commits["nodes"] = items
        node["commits"] = commits
    }
}

// A change of the list of checks (the contexts object) of the PR with this number.
private func editContexts(
    _ root: inout [String: Any], list: String, number: Int,
    _ change: (inout [String: Any]) -> Void
) {
    editCommit(&root, list: list, number: number) { commit in
        var rollup = commit["statusCheckRollup"] as? [String: Any] ?? [:]
        var contexts = rollup["contexts"] as? [String: Any] ?? [:]
        change(&contexts)
        rollup["contexts"] = contexts
        commit["statusCheckRollup"] = rollup
    }
}

// A change of the check nodes of the PR with this number in a list of a poll answer.
private func editChecks(
    _ root: inout [String: Any], list: String, number: Int,
    _ change: (inout [Any]) -> Void
) {
    editContexts(&root, list: list, number: number) { contexts in
        var nodes = contexts["nodes"] as? [Any] ?? []
        change(&nodes)
        contexts["nodes"] = nodes
    }
}

// The node of a check run of an app, with the given IDs. A nil value is JSON null.
private func run(
    _ name: String, app: String, job: Int?, run: Int?, conclusion: String = "FAILURE"
) -> [String: Any] {
    [
        "__typename": "CheckRun", "name": name, "status": "COMPLETED", "conclusion": conclusion,
        "databaseId": job.map { $0 as Any } ?? NSNull(), "detailsUrl": NSNull(),
        "checkSuite": [
            "app": ["slug": app],
            "workflowRun": run.map { ["databaseId": $0] as Any } ?? NSNull(),
        ],
    ]
}

// The GraphQL names of a query text: its fields, arguments, types and words.
private func names(_ text: String) -> Set<String> {
    Set(
        text.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")) }
            .map(String.init).filter { $0.first?.isLetter == true || $0.first == "_" })
}

private let mineHead = String(repeating: "a1", count: 20)

// The faults of the searches and of the lists of a PR. poll-basic has the check fields of an
// earlier query, so a test of these lists on it compares only these faults.
private let listFaults: Set<WireFault> = [
    .toReview, .mine, .reviews, .comments, .opinions, .threads, .threadComments,
]

private func lists(_ answer: PollAnswer) -> [WireFault] {
    answer.faults.filter(listFaults.contains)
}

private func reviewed(_ list: [ReviewedPR], _ number: Int) throws -> ReviewedPR {
    try #require(list.first { $0.key.number == number })
}

// A commit ID of poll-reviewed: the PR number and the commit's place, repeated to 40 digits.
private func oid(_ number: Int, _ place: Int) -> String {
    String(repeating: "\(number)\(place)", count: 10)
}

// poll-reviewed with one search set to a value, or taken out with nil.
private func withSearch(_ name: String, _ value: Any?) throws -> Data {
    try FixtureFiles.edited("poll-reviewed") { root in
        var data = root["data"] as? [String: Any] ?? [:]
        data[name] = value
        root["data"] = data
    }
}

@Suite("the poll answer", .testTimeLimit)
struct PollAnswerTests {
    @Test func theBasicAnswerGivesBothLists() throws {
        let answer = try decoded(FixtureFiles.data("poll-basic"))
        expectEqual(answer.viewer, "viewer-a")
        expectEqual(
            answer.toReview.map(\.key.text),
            ["owner-a/repo-b#101", "owner-a/repo-a#7", "owner-a/repo-b#102"])
        expectEqual(answer.mine.map(\.key.text), ["owner-a/repo-b#90", "owner-a/repo-a#31"])
        #expect(!answer.toReviewCut && !answer.mineCut)
        #expect(answer.errors.isEmpty && answer.dropped == 0 && lists(answer).isEmpty)

        let first = try pull(answer.toReview, 101)
        expectEqual(first.title, "Add search box")
        expectEqual(first.author, "user-a")
        #expect(first.headRef == "feature-101" && first.baseRef == "main")
        #expect(first.headSHA == "aaaa111" && first.ci == .passed)
        expectEqual(first.url.absoluteString, "https://github.com/owner-a/repo-b/pull/101")
        #expect(first.reviews.isEmpty && first.threads.isEmpty && first.decisions.isEmpty)
        try expectEqual(pull(answer.toReview, 102).reviewDecision, .approved)
    }

    @Test func aMyPRCarriesItsConversation() throws {
        let answer = try decoded(FixtureFiles.data("poll-basic"))
        let changes = try pull(answer.mine, 90)
        expectEqual(changes.reviewDecision, .changesRequested)
        expectEqual(changes.reviews.map(\.state), [.changesRequested, .commented])
        expectEqual(changes.decisions.map(\.id.text), ["R_c1"])
        expectEqual(
            changes.reviews[0].author,
            Author(login: "user-e", isBot: false, association: .member))
        #expect(Authors.isCopilot(changes.reviews[1].author))
        let thread = try #require(changes.threads.first)
        #expect(thread.id.text == "T_1" && thread.line == 42 && !thread.isResolved)
        expectEqual(thread.reviewID?.text, "R_c2")
        expectEqual(thread.comments.map(\.body), ["Possible null here."])
        expectEqual(changes.comments.map(\.body), ["Thanks for the update."])
        // One failed check run, and the rollup is failed too.
        #expect(changes.failedChecks == 1 && changes.ci == .failing)
        #expect(changes.viewerPendingReviewID == nil)

        let approved = try pull(answer.mine, 31)
        expectEqual(approved.viewerPendingReviewID?.text, "R_p1")
        #expect(approved.threads.first?.isResolved == true && approved.threads.first?.line == nil)
        expectEqual(approved.failedChecks, 0)
    }

    @Test func aCutListIsMarkedCut() throws {
        let marked = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { $0["pageInfo"] = ["hasNextPage": true] }
        }
        let answer = try decoded(marked)
        #expect(answer.toReviewCut && !answer.mineCut)
        expectEqual(answer.toReview.count, 3)
    }

    @Test func aCutListOfOnePRIsMarkedOnThatPR() throws {
        let answer = try decoded(FixtureFiles.data("poll-truncated"))
        let pr = try pull(answer.mine, 200)
        #expect(pr.truncatedThreads)
        #expect(!pr.truncatedReviews && !pr.truncatedComments && !pr.truncatedChecks)
        #expect(!answer.mineCut)
    }

    @Test func anAnswerWithDataAndErrorsKeepsTheData() throws {
        let partial = try FixtureFiles.edited("poll-basic") { root in
            root["errors"] = [
                ["message": "Could not resolve a team."], ["message": "Could not resolve a team."],
                ["message": "  \u{202E}Second\u{200B} problem\n"], [:],
                ["message": String(repeating: "x", count: 300)],
            ]
        }
        let answer = try decoded(partial)
        #expect(answer.toReview.count == 3 && answer.mine.count == 2)
        expectEqual(answer.errors.count, 4)
        expectEqual(answer.errors[0], "Could not resolve a team.")
        expectEqual(answer.errors[1], "Second problem")
        expectEqual(answer.errors[2], "GitHub gave an error.")
        expectEqual(answer.errors[3].count, 200)
    }

    @Test func anAnswerWithNoDataFails() throws {
        let denied = Data(#"{"data":null,"errors":[{"message":"Bad credentials"}]}"#.utf8)
        expectEqual(PollAnswer.decode(denied), .failure(.refused("Bad credentials")))

        // A missing list next to errors is no usable data, even with a viewer.
        let noMine = Data(
            #"{"data":{"viewer":{"login":"a"},"toReview":{"nodes":[]}},"errors":[{}]}"#.utf8)
        expectEqual(PollAnswer.decode(noMine), .failure(.refused("GitHub gave an error.")))

        expectEqual(PollAnswer.decode(Data("not json".utf8)), .failure(.badAnswer))
        expectEqual(PollAnswer.decode(Data()), .failure(.badAnswer))
        let noViewer = Data(#"{"data":{"toReview":{"nodes":[]}}}"#.utf8)
        expectEqual(PollAnswer.decode(noViewer), .failure(.badAnswer))
        expectEqual(PollAnswer.decode(Data(#"{}"#.utf8)), .failure(.badAnswer))
    }

    @Test func oneBadPullRequestIsDropped() throws {
        let broken = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { search in
                var nodes = search["nodes"] as? [[String: Any]] ?? []
                // 7 gets a name that could leave the folder of the clones.
                nodes[1]["repository"] = ["name": "..", "owner": ["login": "owner-a"]]
                // 102 gets a number that GitHub never gives.
                nodes[2]["number"] = 0
                search["nodes"] = nodes + [[:], ["number": "abc"]]
            }
        }
        let answer = try decoded(broken)
        expectEqual(answer.toReview.map(\.key.number), [101])
        expectEqual(answer.dropped, 4)
        expectEqual(answer.mine.count, 2)
    }

    @Test func aTeamRequestIsToldApartFromADirectOne() throws {
        let answer = try decoded(FixtureFiles.data("poll-basic"))
        let both = try pull(answer.toReview, 101)
        #expect(both.isDirectRequest)
        #expect(both.requestedUsers == ["viewer-a"] && both.requestedTeams == ["team-b"])
        let team = try pull(answer.toReview, 7)
        #expect(!team.isDirectRequest)
        #expect(team.requestedUsers == ["user-c"] && team.requestedTeams == ["team-a"])
        #expect(try pull(answer.toReview, 102).isDirectRequest)
    }

    @Test func theRequestTimeIsTheNewestEventOrTheCreationTime() throws {
        let answer = try decoded(FixtureFiles.data("poll-basic"))
        // A direct request: the newer of the two events for the viewer.
        try expectEqual(pull(answer.toReview, 101).requestedAt, time("2026-11-05T12:30:00Z"))
        // A team request: the team event.
        try expectEqual(pull(answer.toReview, 7).requestedAt, time("2026-11-04T08:00:00Z"))
        // No event: the creation time.
        let none = try pull(answer.toReview, 102)
        expectEqual(none.requestedAt, none.createdAt)

        // A newer team event does not move a direct request, and an event for another user
        // does not either.
        let later = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { search in
                var nodes = search["nodes"] as? [[String: Any]] ?? []
                let items = nodes[0]["timelineItems"] as? [String: Any]
                var events = items?["nodes"] as? [[String: Any]] ?? []
                events.append([
                    "createdAt": "2026-11-09T00:00:00Z",
                    "requestedReviewer": ["__typename": "Team", "slug": "team-b"],
                ])
                events.append([
                    "createdAt": "2026-11-09T01:00:00Z",
                    "requestedReviewer": ["__typename": "User", "login": "user-c"],
                ])
                nodes[0]["timelineItems"] = ["nodes": events]
                search["nodes"] = nodes
            }
        }
        try expectEqual(
            pull(decoded(later).toReview, 101).requestedAt, time("2026-11-05T12:30:00Z"))
    }

    @Test func theViewerOpinionAndTheApprovalsOfOthersComeFromTheLatestReviews() throws {
        let opinions = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { search in
                var nodes = search["nodes"] as? [[String: Any]] ?? []
                func review(_ id: String, _ login: String, _ state: String) -> [String: Any] {
                    [
                        "id": id, "author": ["__typename": "User", "login": login], "state": state,
                        "submittedAt": "2026-11-06T10:00:00Z", "commit": ["oid": "aaaa111"],
                    ]
                }
                nodes[0]["latestOpinionatedReviews"] = [
                    "nodes": [
                        review("R_1", "Viewer-A", "APPROVED"), review("R_2", "user-x", "APPROVED"),
                        review("R_3", "user-y", "CHANGES_REQUESTED"),
                        review("R_4", "user-z", "APPROVED"),
                    ]
                ]
                search["nodes"] = nodes
            }
        }
        let first = try pull(decoded(opinions).toReview, 101)
        let submitted = try time("2026-11-06T10:00:00Z")
        expectEqual(
            first.viewerReviews,
            [ViewerOpinion(state: .approved, commit: "aaaa111", submittedAt: submitted)])
        expectEqual(first.approvals, 2)
        // The list asks who still wants changes (PullRequest.changeRequestOnHead).
        expectEqual(first.changeRequest(besides: "viewer-a")?.author.login, "user-y")
    }

    @Test func aFieldOfTheWrongTypeReadsAsMissingAndTheRestStays() throws {
        let odd = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "toReview", number: 101) {
                $0["title"] = 5
                $0["reviews"] = "x"
                $0["isDraft"] = "yes"
                $0["headRefName"] = ["a"]
            }
        }
        let first = try pull(decoded(odd).toReview, 101)
        #expect(first.title == "" && !first.isDraft && first.headRef == "")
        #expect(first.headSHA == "aaaa111" && first.requestedUsers == ["viewer-a"])
        #expect(try decoded(odd).dropped == 0 && decoded(odd).toReview.count == 3)
    }

    @Test func aMissingListIsMarkedCut() throws {
        let noMine = try FixtureFiles.edited("poll-basic") { root in
            var data = root["data"] as? [String: Any] ?? [:]
            data["mine"] = nil
            data["toReview"] = "not a list"
            root["data"] = data
        }
        let answer = try decoded(noMine)
        #expect(answer.mineCut && answer.toReviewCut)
        #expect(answer.mine.isEmpty && answer.toReview.isEmpty)
    }

    @Test func aResultForAnotherCommitThanTheHeadCountsAsRunning() throws {
        let moved = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { $0["headRefOid"] = "dddd444" }
        }
        try expectEqual(pull(decoded(moved).mine, 31).ci, .running)
        // The same result for the head itself is a pass.
        try expectEqual(pull(decoded(FixtureFiles.data("poll-basic")).mine, 31).ci, .passed)
    }

    @Test func aFailedRollupWithNoFailedCheckInThePageCountsOneFailedCheck() throws {
        let hidden = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                var commits = node["commits"] as? [String: Any] ?? [:]
                var items = commits["nodes"] as? [[String: Any]] ?? []
                var commit = items[0]["commit"] as? [String: Any] ?? [:]
                var rollup = commit["statusCheckRollup"] as? [String: Any] ?? [:]
                rollup["state"] = "ERROR"
                commit["statusCheckRollup"] = rollup
                items[0]["commit"] = commit
                commits["nodes"] = items
                node["commits"] = commits
            }
        }
        let pr = try pull(decoded(hidden).mine, 31)
        #expect(pr.failedChecks == 1 && pr.ci == .failing)
    }

    @Test func eachListOfAPRMarksItsOwnCut() throws {
        func marked(_ field: String, _ flag: String) throws -> PullRequest {
            let data = try FixtureFiles.edited("poll-basic") { root in
                editPR(&root, list: "mine", number: 31) { node in
                    var list = node[field] as? [String: Any] ?? [:]
                    list["pageInfo"] = [flag: true]
                    node[field] = list
                }
            }
            return try pull(decoded(data).mine, 31)
        }
        let reviews = try marked("reviews", "hasNextPage")
        #expect(reviews.truncatedReviews && !reviews.truncatedComments && !reviews.truncatedThreads)
        let opinions = try marked("latestOpinionatedReviews", "hasNextPage")
        #expect(opinions.truncatedReviews && !opinions.truncatedComments)
        let comments = try marked("comments", "hasPreviousPage")
        #expect(comments.truncatedComments && !comments.truncatedReviews)
        let threads = try marked("reviewThreads", "hasPreviousPage")
        #expect(threads.truncatedThreads && !threads.truncatedComments)
        #expect(threads.hasMoreThreads && !comments.hasMoreThreads)
    }

    // A thread that doesn't say whether it's resolved counts as neither resolved nor open.
    @Test func aThreadThatDoesntSayItsResolvedIsUnknown() throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                var threads = node["reviewThreads"] as? [String: Any] ?? [:]
                var items = threads["nodes"] as? [[String: Any]] ?? []
                items[0]["isResolved"] = nil
                threads["nodes"] = items
                node["reviewThreads"] = threads
            }
        }
        let thread = try #require(try pull(decoded(data).mine, 31).threads.first)
        #expect(thread.resolved == nil)
    }

    // 50 PRs and another page say so with the count, and 50 with no other page don't. An error or a
    // PR that Bifrost couldn't read says that some are missing, whatever the count.
    @Test func theGapsOfAnAnswer() throws {
        func answer(more: Bool, error: Bool = false) throws -> PollAnswer {
            let data = try FixtureFiles.edited("poll-basic") { root in
                edit(&root, list: "mine") { mine in
                    let node = (mine["nodes"] as? [[String: Any]])?.first ?? [:]
                    mine["nodes"] = (1...50).map { number in
                        node.merging(["number": number]) { $1 }
                    }
                    mine["pageInfo"] = ["hasNextPage": more]
                }
                if error { root["errors"] = [["message": "No.", "path": ["mine", "nodes", 3]]] }
            }
            return try decoded(data)
        }
        try expectEqual(answer(more: true).gaps, PollAnswer.Gaps(mine: 50))
        try expectEqual(answer(more: false).gaps, PollAnswer.Gaps())
        #expect(try answer(more: false, error: true).gaps.isUnread)
        #expect(PollAnswer(viewer: "user-v", dropped: 1).gaps.isUnread)
        #expect(PollAnswer(viewer: "user-v", reviewedErrors: ["No."]).gaps.isUnread)
        // The searches of what you've reviewed only refresh what Bifrost keeps.
        expectEqual(PollAnswer(viewer: "user-v", reviewedCut: true, closedCut: true).gaps, .init())
    }

    // GitHub gives null for the checks both when there are none and when it couldn't get them, and
    // only the error tells. One about another search says nothing about these.
    @Test(arguments: [nil, "mine", "toReview", "reviewed", ""] as [String?])
    func checksNextToAnErrorArentNoChecks(_ search: String?) throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                node["commits"] = ["nodes": [["commit": ["statusCheckRollup": NSNull()]]]]
            }
            guard let search else { return }
            let path: [String: Any] = search.isEmpty ? [:] : ["path": [search, "nodes", 3]]
            root["errors"] = [["message": "No."].merging(path) { $1 }]
        }
        let isAbout = search == "mine" || search == ""
        let rollup = try pull(decoded(data).mine, 31).checks.rollup
        expectEqual(rollup, isAbout ? .unread : .absent)
    }

    // A thread with 11 comments: the poll has the last 10, and the newest one is an answer to what
    // Bifrost did. Without the first one nobody knows whose thread or which review it is.
    @Test func theEleventhReplyIsRead() throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                var threads = node["reviewThreads"] as? [String: Any] ?? [:]
                var items = threads["nodes"] as? [[String: Any]] ?? []
                items[0]["isResolved"] = false
                items[0]["comments"] = [
                    "pageInfo": ["hasPreviousPage": true],
                    "nodes": (2...11).map { index -> [String: Any] in
                        [
                            "id": "PRRC_\(index)", "databaseId": index,
                            "author": ["login": "user-b", "__typename": "User"],
                            "authorAssociation": "MEMBER", "body": "Reply \(index).",
                            "createdAt": "2026-12-01T10:\(index + 10):00Z",
                            "pullRequestReview": ["id": "PRR_\(index)"],
                        ]
                    },
                ]
                threads["nodes"] = items
                node["reviewThreads"] = threads
            }
        }
        let answer = try decoded(data)
        let pr = try pull(answer.mine, 31)
        var thread = try #require(pr.threads.first)
        #expect(thread.comments.count == 10 && thread.comments.last?.body == "Reply 11.")
        #expect(thread.commentsCut && thread.lacksFirst && thread.reviewID == nil)
        // The list of conversations itself is whole.
        #expect(pr.truncatedThreads && !pr.hasMoreThreads)
        // Bifrost answered after the tenth comment, so the eleventh makes it work again.
        var state = PRState()
        state.handled[thread.id] = Handled(
            at: try time("2026-12-01T10:20:30Z"), lastReplyAt: try time("2026-12-01T10:20:30Z"))
        func open(_ state: PRState) -> OpenItems {
            OpenItems(
                threads: [thread], reviews: [], comments: [], viewer: answer.viewer, state: state,
                baseline: [], since: nil)
        }
        expectEqual(open(state).work.map(\.id), [thread.id])
        // One that Bifrost doesn't know waits on the row, and starts nothing by itself.
        #expect(open(PRState()).older.map(\.id) == [thread.id] && open(PRState()).work.isEmpty)
        // You answered the tenth yourself before Bifrost got to it, so there's nothing left to do.
        state.handled[thread.id] = Handled(
            at: try time("2026-12-01T10:19:30Z"), lastReplyAt: try time("2026-12-01T10:19:30Z"))
        thread.comments[9].author.login = answer.viewer
        #expect(open(state).work.isEmpty)
    }

    @Test func aThreadWithMoreCommentsMarksTheThreadsCut() throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                var threads = node["reviewThreads"] as? [String: Any] ?? [:]
                var items = threads["nodes"] as? [[String: Any]] ?? []
                var comments = items[0]["comments"] as? [String: Any] ?? [:]
                comments["pageInfo"] = ["hasNextPage": true]
                items[0]["comments"] = comments
                threads["nodes"] = items
                node["reviewThreads"] = threads
            }
        }
        #expect(try pull(decoded(data).mine, 31).truncatedThreads)
    }

    @Test func moreChecksThanThePageMarkTheChecksCut() throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                var commits = node["commits"] as? [String: Any] ?? [:]
                var items = commits["nodes"] as? [[String: Any]] ?? []
                var commit = items[0]["commit"] as? [String: Any] ?? [:]
                var rollup = commit["statusCheckRollup"] as? [String: Any] ?? [:]
                var contexts = rollup["contexts"] as? [String: Any] ?? [:]
                contexts["pageInfo"] = ["hasNextPage": true]
                rollup["contexts"] = contexts
                commit["statusCheckRollup"] = rollup
                items[0]["commit"] = commit
                commits["nodes"] = items
                node["commits"] = commits
            }
        }
        let pr = try pull(decoded(data).mine, 31)
        #expect(pr.truncatedChecks && !pr.truncatedReviews)
    }

    @Test func theQueryAddsOnlyTheNewFields() throws {
        let query = PollQuery.query
        #expect(query.isRead)
        let text = query.text
        let mineStart = try #require(text.range(of: "fragment MineFields"))
        let toReviewStart = try #require(text.range(of: "fragment ToReviewFields"))
        let toReview = String(text[toReviewStart.lowerBound..<mineStart.lowerBound])
        let mine = String(text[mineStart.lowerBound...])
        // The base commit, the merge state, the test merge and the last change of the target: both.
        for part in [
            "baseRefOid", "mergeable", "potentialMergeCommit { oid statusCheckRollup { state } }",
            "itemTypes: [BASE_REF_CHANGED_EVENT, AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT]",
            "... on BaseRefChangedEvent { createdAt }",
            "... on AutomaticBaseChangeSucceededEvent { createdAt }",
        ] {
            #expect(mine.contains(part) && toReview.contains(part), "\(part)")
        }
        // The Merge button's fields: only a PR of the user, and only plain fields, so the poll
        // costs no more. The settings come through baseRepository, which may be null, so an error
        // in one of them can't take the whole PR with it.
        let merge = [
            "mergeStateStatus",
            "baseRepository { viewerDefaultMergeMethod squashMergeAllowed mergeCommitAllowed "
                + "rebaseMergeAllowed viewerPermission }",
        ]
        for part in merge {
            #expect(mine.contains(part) && !toReview.contains(part), "\(part)")
        }
        // My PRs reads 100 checks, For review 20, and both read the same check fields.
        #expect(mine.contains("contexts(first: 100)") && !mine.contains("contexts(first: 20)"))
        #expect(
            toReview.contains("contexts(first: 20)") && !toReview.contains("contexts(first: 100)"))
        for part in [
            "name status conclusion databaseId detailsUrl", "startedAt",
            "createdAt app { slug }", "workflowRun { databaseId createdAt workflow { name } }",
            "... on StatusContext { context state targetUrl createdAt }",
        ] {
            #expect(mine.contains(part) && toReview.contains(part), "\(part)")
        }
        // Each other name is a name of the earlier query: GitHub must know each new one.
        let earlier: Set<String> = [
            "query", "Poll", "toReview", "String", "mine", "viewer", "login", "search", "type",
            "ISSUE", "first", "pageInfo", "hasNextPage", "nodes", "on", "PullRequest",
            "ToReviewFields", "MineFields", "fragment", "number", "title", "isDraft", "additions",
            "deletions", "createdAt", "updatedAt", "repository", "name", "owner", "author",
            "reviewDecision", "reviewRequests", "requestedReviewer", "__typename", "User", "Team",
            "slug", "timelineItems", "last", "itemTypes", "REVIEW_REQUESTED_EVENT",
            "ReviewRequestedEvent", "pendingReviews", "reviews", "states", "PENDING", "id",
            "latestOpinionatedReviews", "authorAssociation", "state", "submittedAt", "commit",
            "oid", "databaseId", "body", "url", "reviewThreads", "hasPreviousPage", "isResolved",
            "path", "line", "comments", "pullRequestReview", "commits", "statusCheckRollup",
            "contexts", "CheckRun", "conclusion", "StatusContext", "headRefName", "headRefOid",
            "baseRefName", "isCrossRepository",
        ]
        // The reviewed and closed searches add their own names. Their fragment comes before
        // ToReviewFields, so it's in neither slice above.
        let added: Set<String> = [
            "mergeable", "baseRefOid", "status", "detailsUrl", "checkSuite", "app", "workflowRun",
            "context", "targetUrl", "reviewed", "closed", "ReviewedFields", "mergedAt", "closedAt",
            "latestReviews", "recentCommits", "mergeStateStatus", "baseRepository",
            "viewerDefaultMergeMethod", "squashMergeAllowed", "mergeCommitAllowed",
            "rebaseMergeAllowed", "startedAt", "potentialMergeCommit", "retarget",
            "BASE_REF_CHANGED_EVENT", "AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT",
            "BaseRefChangedEvent", "AutomaticBaseChangeSucceededEvent", "viewerPermission",
            "workflow", "changedFiles",
        ]
        expectEqual(names(text), earlier.union(added))
        #expect(!toReview.contains("ReviewedFields on") && !mine.contains("ReviewedFields on"))
    }

    @Test func aMinePRReadsMergeableTheBaseCommitAndTheFailedJobs() throws {
        let answer = try decoded(FixtureFiles.data("poll-mine-health"))
        #expect(answer.faults.isEmpty && answer.dropped == 0)
        let pr = try pull(answer.mine, 55)
        expectEqual(pr.mergeable, .conflicting)
        expectEqual(pr.baseSHA, String(repeating: "b2", count: 20))
        expectEqual(pr.headSHA, mineHead)
        let checks = pr.checks
        #expect(checks.onHead && !checks.cut)
        expectEqual(checks.verdict, .failing(checks.failedJobs))
        let build = HeadCheck(
            name: "build", outcome: .failed("FAILURE"),
            source: .actions(job: try #require(JobID(101)), run: try #require(RunID(9001))),
            url: URL(string: "https://github.com/owner-a/repo-a/actions/runs/9001/job/101"))
        // A cancelled job is a failed check, but no CI round acts on it.
        expectEqual(checks.failedJobs, [build])
        expectEqual(checks.jobKey, [try #require(JobID(101))])
        let order = ["lint", "build", "deploy", "Preview", "ci/legacy", "docs"]
        expectEqual(checks.checks.map(\.name), order)
        expectEqual(checks.checks[0].outcome, .passed)
        expectEqual(checks.checks[2].outcome, .failed("CANCELLED"))
        // The rules of the failed count and of the CI state stay.
        #expect(pr.failedChecks == 4 && pr.ci == .failing)
    }

    // A PR of the user reads what the Merge button needs: GitHub's merge status and the merge
    // settings of its base repository for the viewer, with the allowed methods in GitHub's order.
    // A For review PR reads neither.
    @Test func aMinePRReadsTheFieldsOfTheMergeButton() throws {
        let answer = try decoded(FixtureFiles.data("poll-mine-health"))
        let pr = try pull(answer.mine, 55)
        #expect(pr.mergeStatus == .dirty && !pr.isDraft)
        let settings = MergeSettings(allowed: [.merge, .squash], viewerDefault: .squash)
        expectEqual(pr.mergeSettings, settings)
        #expect(!pr.canWrite)
        for (permission, canWrite) in [("WRITE", true), ("ADMIN", true), ("READ", false)] {
            let data = try FixtureFiles.edited("poll-mine-health") { root in
                editPR(&root, list: "mine", number: 55) { node in
                    var repository = node["baseRepository"] as? [String: Any] ?? [:]
                    repository["viewerPermission"] = permission
                    node["baseRepository"] = repository
                }
            }
            #expect(try pull(decoded(data).mine, 55).canWrite == canWrite, "\(permission)")
        }
        let toReview = try pull(answer.toReview, 12)
        #expect(toReview.mergeStatus == nil && toReview.mergeSettings == nil)
        // A field that's missing or that Bifrost can't read is logged, and the PR stays with no
        // Merge button.
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                node["mergeStateStatus"] = "SOMETIMES"
                var repository = node["baseRepository"] as? [String: Any] ?? [:]
                repository["viewerDefaultMergeMethod"] = "FAST_FORWARD"
                repository["squashMergeAllowed"] = nil
                repository["rebaseMergeAllowed"] = "no"
                node["baseRepository"] = repository
            }
        }
        let bad = try decoded(data)
        let kept = try pull(bad.mine, 55)
        #expect(kept.title == "Move the parser" && kept.mergeable == .conflicting)
        #expect(kept.mergeStatus == nil && kept.mergeSettings == nil)
        expectEqual(
            bad.faults,
            [
                .rebaseMergeAllowed, .squashMergeAllowed, .viewerDefaultMergeMethod,
                .mergeStateStatus,
            ])
        // Each status GitHub documents reads, so a status short of CLEAN is no fault.
        let statuses = [
            "BEHIND", "BLOCKED", "CLEAN", "DIRTY", "DRAFT", "HAS_HOOKS", "UNKNOWN", "UNSTABLE",
        ]
        for status in statuses {
            let data = try FixtureFiles.edited("poll-mine-health") { root in
                editPR(&root, list: "mine", number: 55) { $0["mergeStateStatus"] = status }
            }
            let answer = try decoded(data)
            try expectEqual(pull(answer.mine, 55).mergeStatus?.rawValue, status)
            #expect(answer.faults.isEmpty, "\(status)")
        }
    }

    // A null or missing value in any of the Merge button's fields, or a null base repository
    // (where GitHub puts an error in one of its fields), only hides the button: the PR stays in My
    // PRs with everything else it had, and the log names the field.
    @Test func aNullMergeFieldOnlyHidesTheButton() throws {
        let fields: [(String, [WireFault])] = [
            ("mergeStateStatus", [.mergeStateStatus]),
            ("viewerDefaultMergeMethod", [.viewerDefaultMergeMethod]),
            ("squashMergeAllowed", [.squashMergeAllowed]),
            ("mergeCommitAllowed", [.mergeCommitAllowed]),
            ("rebaseMergeAllowed", [.rebaseMergeAllowed]),
        ]
        for (field, faults) in fields {
            for missing in [true, false] {
                let data = try FixtureFiles.edited("poll-mine-health") { root in
                    editPR(&root, list: "mine", number: 55) { node in
                        let value: Any? = missing ? nil : NSNull()
                        if field == "mergeStateStatus" {
                            node[field] = value
                        } else {
                            var repository = node["baseRepository"] as? [String: Any] ?? [:]
                            repository[field] = value
                            node["baseRepository"] = repository
                        }
                    }
                }
                let answer = try decoded(data)
                #expect(answer.mine.count == 1 && answer.dropped == 0, "\(field)")
                let pr = try pull(answer.mine, 55)
                #expect(pr.mergeStatus == nil || pr.mergeSettings == nil, "\(field)")
                #expect(pr.title == "Move the parser" && pr.mergeable == .conflicting)
                expectEqual(answer.faults, faults, "\(field) \(missing)")
            }
        }
        for value in [nil, NSNull()] as [Any?] {
            let data = try FixtureFiles.edited("poll-mine-health") { root in
                editPR(&root, list: "mine", number: 55) { $0["baseRepository"] = value }
            }
            let answer = try decoded(data)
            let pr = try pull(answer.mine, 55)
            #expect(pr.mergeSettings == nil && pr.mergeStatus == .dirty)
            #expect(pr.key.repo.name == "repo-a" && answer.dropped == 0)
            expectEqual(
                answer.faults,
                [
                    .mergeCommitAllowed, .rebaseMergeAllowed, .squashMergeAllowed,
                    .viewerDefaultMergeMethod,
                ])
        }
    }

    // A PR of the user that leaves out its draft flag, or gives it in another form, reads as a
    // draft, so it never shows the Merge button, and the log names the field. A For review PR
    // doesn't use the flag, so it stays as it was.
    @Test func aMissingDraftFlagReadsAsADraft() throws {
        for value in [nil, NSNull(), "yes"] as [Any?] {
            let data = try FixtureFiles.edited("poll-mine-health") { root in
                editPR(&root, list: "mine", number: 55) { $0["isDraft"] = value }
                editPR(&root, list: "toReview", number: 12) { $0["isDraft"] = value }
            }
            let answer = try decoded(data)
            #expect(try pull(answer.mine, 55).isDraft)
            #expect(try !pull(answer.toReview, 12).isDraft)
            expectEqual(answer.faults, [.isDraft])
        }
    }

    @Test func aToReviewPRReadsNoMergeableState() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "toReview", number: 12) { $0["mergeable"] = "CONFLICTING" }
        }
        let answer = try decoded(data)
        let pr = try pull(answer.toReview, 12)
        #expect(pr.mergeable == nil && pr.baseSHA == "")
        #expect(answer.faults.isEmpty)
        // A For review PR reads its checks too. A job that runs keeps the checks running.
        #expect(pr.checks.onHead && pr.checks.verdict == .running && pr.checks.failedJobs.isEmpty)
        expectEqual(pr.checks.checks.map(\.outcome), [.running])
        expectEqual(pr.ci, .running)
    }

    // What GitHub says about its test merge, next to a head that passed. The row, the reason at
    // Approve and the count of failed checks follow the one reading. While GitHub works it out, a
    // commit it still lists is the one for the old head or target, so its result doesn't count.
    @Test func theTestMergeReadsByGitHubsOwnWord() throws {
        func commit(_ state: String?) -> [String: Any] {
            [
                "oid": String(repeating: "c", count: 40),
                "statusCheckRollup": state.map { ["state": $0] as Any } ?? NSNull(),
            ]
        }
        let table: [(String?, Any?, TestMerge, CIState)] = [
            ("MERGEABLE", commit(nil), .made(.absent), .passed),
            ("MERGEABLE", commit("SUCCESS"), .made(.passed), .passed),
            ("MERGEABLE", commit("FAILURE"), .made(.failing), .failing),
            ("MERGEABLE", commit("PENDING"), .made(.running), .running),
            ("MERGEABLE", commit("NEWWORD"), .made(.unread), .passed),
            ("MERGEABLE", ["oid": "c"], .made(.unread), .passed),
            ("UNKNOWN", NSNull(), .beingMade, .passed),
            ("UNKNOWN", commit("FAILURE"), .beingMade, .passed),
            ("UNKNOWN", commit("SUCCESS"), .beingMade, .passed),
            ("CONFLICTING", NSNull(), .none, .passed),
            ("MERGEABLE", nil, .unread, .passed),
            (nil, NSNull(), .unread, .passed),
            ("NEWWORD", commit("SUCCESS"), .unread, .passed),
        ]
        for (index, (mergeable, merge, expected, ci)) in table.enumerated() {
            let data = try FixtureFiles.edited("poll-mine-health") { root in
                for (list, number) in [("mine", 55), ("toReview", 12)] {
                    editPR(&root, list: list, number: number) { node in
                        node["mergeable"] = mergeable
                        node["potentialMergeCommit"] = merge
                    }
                    editCommit(&root, list: list, number: number) { commit in
                        commit["statusCheckRollup"] = [
                            "state": "SUCCESS",
                            "contexts": ["nodes": [Any](), "pageInfo": ["hasNextPage": false]],
                        ]
                    }
                }
            }
            let answer = try decoded(data)
            for pr in [try pull(answer.mine, 55), try pull(answer.toReview, 12)] {
                #expect(pr.checks.testMerge == expected && pr.ci == ci, "\(index)")
                expectEqual(pr.failedChecks, (ci == .failing ? 1 : 0), "\(index)")
                expectEqual(pr.checks.verdict, .passed)
            }
        }
    }

    // A job began when its run was created, so a re-run keeps the first time. A check of another
    // app has its own start, or else the time of its suite. The target changed at its last event.
    @Test func theTimesOfTheChecksAndTheTargetRead() throws {
        let (first, later) = ("2026-11-02T10:00:00Z", "2026-11-02T12:00:00Z")
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                node["retarget"] = ["nodes": [["createdAt": "2026-11-02T11:00:00Z"]]]
            }
            editChecks(&root, list: "mine", number: 55) { nodes in
                func timed(_ name: String, run created: String?, own: String?) -> [String: Any] {
                    var node = run(name, app: "github-actions", job: 104, run: 9)
                    var suite = node["checkSuite"] as? [String: Any] ?? [:]
                    suite["createdAt"] = first
                    if let created {
                        suite["workflowRun"] = ["databaseId": 9, "createdAt": created]
                    }
                    node["checkSuite"] = suite
                    node["startedAt"] = own
                    return node
                }
                nodes = [
                    timed("again", run: first, own: later), timed("own", run: nil, own: later),
                    timed("suite", run: nil, own: nil),
                    [
                        "__typename": "StatusContext", "context": "status", "state": "SUCCESS",
                        "createdAt": first,
                    ],
                ]
            }
        }
        let checks = try pull(decoded(data).mine, 55).checks
        expectEqual(checks.targetChanged, (try time("2026-11-02T11:00:00Z")))
        expectEqual(
            checks.checks.map(\.began),
            [try time(first), try time(later), try time(first), try time(first)])
        expectEqual(checks.beforeTarget.map(\.name), ["again", "suite", "status"])
        let without = try pull(decoded(FixtureFiles.data("poll-mine-health")).mine, 55).checks
        #expect(without.targetChanged == nil && without.beforeTarget.isEmpty)
    }

    // Jobs with one name in two workflows are two checks. One that ran twice for its workflow, for
    // the push and for the PR, is one.
    @Test func aJobIsToldApartByItsWorkflow() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editChecks(&root, list: "mine", number: 55) { nodes in
                nodes = [("CI", "test"), ("CI", "test"), ("Nightly", "test"), ("CI", "lint")]
                    .map { workflow, name in
                        var node = run(name, app: "github-actions", job: 104, run: 9)
                        var suite = node["checkSuite"] as? [String: Any] ?? [:]
                        suite["workflowRun"] = ["databaseId": 9, "workflow": ["name": workflow]]
                        node["checkSuite"] = suite
                        return node
                    }
            }
        }
        let checks = try pull(decoded(data).mine, 55).checks.checks
        expectEqual(checks.map(\.workflow), ["CI", "CI", "Nightly", "CI"])
        expectEqual(
            checks.map { $0.name(among: checks) },
            ["CI / test", "CI / test", "Nightly / test", "lint"])
        expectEqual(checks[0].name(among: Array(checks.prefix(2))), "test")
    }

    @Test func aCheckOfAnotherAppOrAStatusIsNotAnActionsJob() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editChecks(&root, list: "mine", number: 55) { nodes in
                nodes.append(run("no-run", app: "github-actions", job: 104, run: nil))
                nodes.append(run("no-job", app: "github-actions", job: nil, run: 9001))
                nodes.append(run("other", app: "other-ci", job: 105, run: 9001))
            }
        }
        let answer = try decoded(data)
        let checks = try pull(answer.mine, 55).checks
        expectEqual(checks.jobKey, [try #require(JobID(101))])
        expectEqual(
            checks.others.map(\.name), ["Preview", "ci/legacy", "no-run", "no-job", "other"])
        expectEqual(
            checks.others.map(\.source),
            [
                .app("preview-app"), .status, .app("github-actions"), .app("github-actions"),
                .app("other-ci"),
            ])
        expectEqual(checks.others[0].url?.absoluteString, "https://preview.example.com/builds/5005")
        expectEqual(checks.others[1].url?.absoluteString, "https://ci.example.com/jobs/77")
        // A job of GitHub Actions without its IDs is logged.
        expectEqual(answer.faults, [.runID, .jobID])
    }

    // A skipped or neutral check only has another word beside it. It passes, and approving is as
    // it is after a success.
    @Test(arguments: [
        ("SUCCESS", nil), ("SKIPPED", PassedAs.skipped), ("NEUTRAL", PassedAs.neutral),
    ] as [(String, PassedAs?)])
    func aSkippedCheckCountsAsPassed(_ conclusion: String, _ passedAs: PassedAs?) throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editCommit(&root, list: "mine", number: 55) { commit in
                var rollup = commit["statusCheckRollup"] as? [String: Any] ?? [:]
                rollup["state"] = "SUCCESS"
                commit["statusCheckRollup"] = rollup
            }
            editChecks(&root, list: "mine", number: 55) { nodes in
                nodes = [
                    run("lint", app: "github-actions", job: 1, run: 2, conclusion: conclusion)
                ]
            }
        }
        var checks = try pull(decoded(data).mine, 55).checks
        expectEqual(checks.checks.map(\.outcome), [.passed])
        expectEqual(checks.checks.map(\.passedAs), [passedAs])
        #expect(checks.verdict == .passed && checks.failedJobs.isEmpty)
        // This answer is about the head's own checks and has none of the test merge.
        checks.testMerge = .none
        #expect(ApproveGuard.refusal(of: checks) == nil)
    }

    @Test func aBadCheckFieldKeepsThePR() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                node["mergeable"] = "SOMETIMES"
                node["baseRefOid"] = 7
            }
            editChecks(&root, list: "mine", number: 55) { nodes in
                var lint = nodes[0] as? [String: Any] ?? [:]
                lint["status"] = 5
                lint["conclusion"] = NSNull()
                nodes[0] = lint
                var build = nodes[1] as? [String: Any] ?? [:]
                build["databaseId"] = "101"
                build["detailsUrl"] = "javascript:alert(1)"
                nodes[1] = build
                var status = nodes[4] as? [String: Any] ?? [:]
                status["state"] = ["ERROR"]
                nodes[4] = status
                nodes.append(NSNull())
                nodes.append(["__typename": "NewKind", "name": "x"])
            }
        }
        let answer = try decoded(data)
        #expect(answer.dropped == 0 && answer.mine.count == 1)
        let pr = try pull(answer.mine, 55)
        #expect(pr.title == "Move the parser" && pr.headSHA == mineHead)
        #expect(pr.mergeable == nil && pr.baseSHA == "")
        // The bad check fields read as missing: no job to act on, and nothing looks done.
        let checks = pr.checks
        #expect(checks.checks.count == 6 && checks.cut && checks.verdict == .unread)
        #expect(checks.checks[0].outcome == .running && checks.checks[4].outcome == .running)
        #expect(checks.failedJobs.isEmpty && checks.checks[1].url == nil)
        expectEqual(checks.checks[1].source, .app("github-actions"))
        expectEqual(
            answer.faults,
            [
                .jobID, .checkRunStatus, .statusState, .baseRefOid, .checkNode, .mergeable,
            ])
    }

    @Test func aRollupWithNoReadableChecksIsCut() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                var commits = node["commits"] as? [String: Any] ?? [:]
                var items = commits["nodes"] as? [[String: Any]] ?? []
                var commit = items[0]["commit"] as? [String: Any] ?? [:]
                commit["statusCheckRollup"] = ["state": "FAILURE", "contexts": "none"]
                items[0]["commit"] = commit
                commits["nodes"] = items
                node["commits"] = commits
            }
        }
        let answer = try decoded(data)
        let pr = try pull(answer.mine, 55)
        #expect(pr.checks.checks.isEmpty && pr.checks.cut && pr.checks.verdict == .unread)
        expectEqual(pr.failedChecks, 1)
        expectEqual(answer.faults, [.contexts])

        // A rollup GitHub left out gives an empty list, never a pass and never no checks.
        let none = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                node["commits"] = ["nodes": [["commit": ["oid": mineHead]]]]
            }
        }
        let bare = try pull(decoded(none).mine, 55)
        expectEqual(bare.checks, HeadChecks(checks: [], cut: false, onHead: true))
        expectEqual(bare.checks.verdict, .unread)
    }

    @Test func aJobIDAboveThe32BitRangeKeepsItsValue() throws {
        // GitHub gives these IDs in full, although the schema says Int.
        let job = 135_562_930_272, run = 44_524_952_431
        let page = "https://github.com/owner-a/repo-a/actions/runs/\(run)/job/\(job)"
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editChecks(&root, list: "mine", number: 55) { nodes in
                var build = nodes[1] as? [String: Any] ?? [:]
                build["databaseId"] = job
                build["detailsUrl"] = page
                build["checkSuite"] = [
                    "app": ["slug": "github-actions"], "workflowRun": ["databaseId": run],
                ]
                nodes[1] = build
            }
        }
        let answer = try decoded(data)
        let checks = try pull(answer.mine, 55).checks
        let failed = try #require(checks.failedJobs.first)
        let ids = (job: try #require(JobID(job)), run: try #require(RunID(run)))
        expectEqual(failed.source, .actions(job: ids.job, run: ids.run))
        #expect(failed.job?.value == 135_562_930_272 && checks.jobKey.count == 1)
        #expect(answer.faults.isEmpty)

        // A null databaseId leaves the job status only, also with a good link.
        let noID = try FixtureFiles.edited("poll-mine-health") { root in
            editChecks(&root, list: "mine", number: 55) { nodes in
                var build = nodes[1] as? [String: Any] ?? [:]
                build["databaseId"] = NSNull()
                nodes[1] = build
            }
        }
        let bare = try decoded(noID)
        let build = try #require(try pull(bare.mine, 55).checks.checks.first { $0.name == "build" })
        #expect(build.source == .app("github-actions") && build.url != nil)
        #expect(try pull(bare.mine, 55).checks.failedJobs.isEmpty)
        expectEqual(bare.faults, [.jobID])
    }

    @Test func aCheckListWithNoNodesIsUnknownNotEmpty() throws {
        func read(_ change: (inout [String: Any]) -> Void) throws -> PollAnswer {
            try decoded(
                FixtureFiles.edited("poll-mine-health") { root in
                    editContexts(&root, list: "mine", number: 55, change)
                })
        }
        // GitHub sends nodes null, with an error, when it can't list the checks.
        for answer in [
            try read { $0["nodes"] = NSNull() }, try read { $0["nodes"] = nil },
            try read { $0["nodes"] = "none" },
        ] {
            let pr = try pull(answer.mine, 55)
            #expect(pr.checks.checks.isEmpty && pr.checks.cut && pr.checks.verdict == .unread)
            #expect(pr.checks.failedJobs.isEmpty && pr.truncatedChecks)
            expectEqual(answer.faults, [.contextsNodes])
            // The rollup state still counts one failed check.
            #expect(pr.failedChecks == 1 && pr.ci == .failing)
        }
        // A full page with no readable page info can lack checks too.
        for answer in [
            try read { $0["pageInfo"] = nil }, try read { $0["pageInfo"] = [String: Any]() },
            try read { $0["pageInfo"] = ["hasNextPage": "no"] },
        ] {
            let checks = try pull(answer.mine, 55).checks
            #expect(checks.checks.count == 6 && checks.cut && checks.verdict == .unread)
            expectEqual(answer.faults, [.contextsPageInfo])
        }
    }

    @Test func aRollupOfTheWrongTypeIsUnknownNotEmpty() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editCommit(&root, list: "mine", number: 55) { $0["statusCheckRollup"] = "FAILURE" }
        }
        let answer = try decoded(data)
        let pr = try pull(answer.mine, 55)
        #expect(pr.checks.checks.isEmpty && pr.checks.cut && pr.checks.verdict == .unread)
        expectEqual(answer.faults, [.rollup])
        // A null rollup is a head with no checks, with no fault.
        let none = try FixtureFiles.edited("poll-mine-health") { root in
            editCommit(&root, list: "mine", number: 55) { $0["statusCheckRollup"] = NSNull() }
        }
        let bare = try decoded(none)
        #expect(try pull(bare.mine, 55).checks.verdict == .noChecks && bare.faults.isEmpty)
    }

    @Test func aSearchWithNoNodesOrPageInfoIsCut() throws {
        let noNodes = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "mine") { $0["nodes"] = NSNull() }
        }
        let empty = try decoded(noNodes)
        #expect(empty.mineCut && empty.mine.isEmpty && !empty.toReviewCut)
        expectEqual(lists(empty), [.mine])
        let noInfo = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { $0["pageInfo"] = nil }
        }
        let full = try decoded(noInfo)
        #expect(full.toReviewCut && full.toReview.count == 3 && !full.mineCut)
        expectEqual(lists(full), [.toReview])
    }

    @Test func aConversationListWithNoNodesIsMarkedCut() throws {
        let data = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "mine", number: 31) { node in
                node["reviewThreads"] = ["nodes": NSNull(), "pageInfo": ["hasPreviousPage": false]]
                node["comments"] = nil
                node["reviews"] = ["nodes": [Any]()]
            }
        }
        let answer = try decoded(data)
        let pr = try pull(answer.mine, 31)
        #expect(pr.truncatedThreads && pr.truncatedComments && pr.truncatedReviews)
        #expect(pr.threads.isEmpty && pr.comments.isEmpty)
        expectEqual(lists(answer), [.comments, .threads, .reviews])
        // A For review PR asks for the latest opinions, and a thread for its comments.
        let opinions = try FixtureFiles.edited("poll-basic") { root in
            editPR(&root, list: "toReview", number: 7) { $0["latestOpinionatedReviews"] = nil }
            editPR(&root, list: "mine", number: 90) { node in
                var threads = node["reviewThreads"] as? [String: Any] ?? [:]
                var items = threads["nodes"] as? [[String: Any]] ?? []
                items[0]["comments"] = ["nodes": [Any]()]
                threads["nodes"] = items
                node["reviewThreads"] = threads
            }
        }
        let other = try decoded(opinions)
        #expect(try pull(other.toReview, 7).truncatedReviews)
        #expect(try pull(other.mine, 90).truncatedThreads)
        expectEqual(lists(other), [.opinions, .threadComments])
        // A For review PR does not ask for the conversation, so it is not cut for it.
        let toReview = try pull(decoded(FixtureFiles.data("poll-mine-health")).toReview, 12)
        #expect(!toReview.truncatedThreads && !toReview.truncatedComments)
        #expect(!toReview.truncatedReviews)
    }

    @Test func aMissingHeadCommitOrBranchIsLogged() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editPR(&root, list: "mine", number: 55) { node in
                node["headRefName"] = nil
                node["baseRefName"] = 3
            }
            editPR(&root, list: "toReview", number: 12) { node in
                node["commits"] = ["nodes": [Any]()]
                node["headRefOid"] = NSNull()
            }
        }
        let answer = try decoded(data)
        expectEqual(answer.faults, [.baseRefName, .commit, .headRefName, .headRefOid])
        #expect(try !pull(answer.toReview, 12).checks.onHead)
        // A commit with no ID is logged too.
        let noID = try FixtureFiles.edited("poll-mine-health") { root in
            editCommit(&root, list: "mine", number: 55) { $0["oid"] = nil }
        }
        let other = try decoded(noID)
        expectEqual(other.faults, [.commitOid])
        try expectEqual(pull(other.mine, 55).checks.verdict, .unread)
    }

    @Test func aSlugOfTheWrongTypeIsLogged() throws {
        let data = try FixtureFiles.edited("poll-mine-health") { root in
            editChecks(&root, list: "mine", number: 55) { nodes in
                var build = nodes[1] as? [String: Any] ?? [:]
                build["checkSuite"] = ["app": ["slug": 5], "workflowRun": ["databaseId": 9001]]
                nodes[1] = build
            }
        }
        let answer = try decoded(data)
        let checks = try pull(answer.mine, 55).checks
        #expect(checks.failedJobs.isEmpty && checks.others.first?.source == .app(""))
        expectEqual(answer.faults, [.appSlug])
    }

    // The PRs you've reviewed, with Fixtures/poll-reviewed.json: 301 to 306 are open and 307 and
    // 308 closed, and 306 is in For review as well, as its author asked for a second review.

    @Test func thePollAsksForTheReviewedSearches() {
        let query = PollQuery.query
        let reviewed = "is:pr is:open reviewed-by:@me -author:@me archived:false sort:updated-desc"
        let closed = "is:pr is:closed reviewed-by:@me -author:@me archived:false sort:updated-desc"
        expectEqual(query.variables["reviewed"], .string(reviewed))
        expectEqual(query.variables["closed"], .string(closed))
        #expect(PollQuery.reviewedSearch == reviewed && PollQuery.closedSearch == closed)
        // Both searches read the same fields, and the closed one reads fewer PRs.
        for part in [
            "$reviewed: String!", "$closed: String!",
            "reviewed: search(query: $reviewed, type: ISSUE, first: 50)",
            "closed: search(query: $closed, type: ISSUE, first: 30)",
            "number title updatedAt state mergedAt closedAt headRefOid baseRefName baseRefOid",
            "latestOpinionatedReviews(first: 20) { nodes { id author { login __typename }",
            "latestReviews(first: 20) { nodes { author { login } state submittedAt commit { oid",
            "recentCommits: commits(last: 20) { nodes { commit { oid } } }",
            "reviewRequests(first: ",
        ] {
            #expect(query.text.contains(part), "\(part)")
        }
        expectEqual(query.text.components(separatedBy: "...ReviewedFields").count, 3)
        #expect(!query.text.contains("reviewed-by"))
    }

    @Test func theReviewedAnswerGivesTheOpenAndTheClosedPRs() throws {
        let answer = try decoded(FixtureFiles.data("poll-reviewed"))
        expectEqual(answer.viewer, "viewer-a")
        expectEqual(answer.reviewed.map(\.key.number), [301, 306, 304, 303, 305, 302])
        expectEqual(answer.closed.map(\.key.number), [308, 307])
        #expect(answer.toReview.map(\.key.number) == [306] && answer.mine.isEmpty)
        #expect(!answer.reviewedCut && !answer.closedCut && !answer.toReviewCut)
        #expect(answer.faults.isEmpty && answer.dropped == 0 && answer.errors.isEmpty)
        // GitHub having more marks the list cut, with no fault.
        let more = try FixtureFiles.edited("poll-reviewed") { root in
            edit(&root, list: "closed") { $0["pageInfo"] = ["hasNextPage": true] }
        }
        let cut = try decoded(more)
        #expect(cut.closedCut && !cut.reviewedCut && cut.closed.count == 2 && cut.faults.isEmpty)
    }

    @Test func aReviewedPRCarriesYourVerdictAndTheCommitsSince() throws {
        let answer = try decoded(FixtureFiles.data("poll-reviewed"))
        let pr = try reviewed(answer.reviewed, 301)
        expectEqual(pr.key.text, "owner-a/repo-d#301")
        #expect(pr.title == "Add a retry to the upload" && pr.author == "author-b")
        try expectEqual(pr.updatedAt, time("2026-12-06T08:00:00Z"))
        #expect(pr.closure == nil && pr.closedAt == nil)
        // Another reviewer's newer comment isn't yours.
        let approval = YourReview(
            verdict: .approve, at: try time("2026-12-01T10:00:00Z"), commit: oid(301, 2))
        expectEqual(pr.yours, approval)
        expectEqual(pr.since, .count(2))
        // A change request, with one commit pushed after it.
        let asked = try reviewed(answer.reviewed, 306)
        #expect(asked.yours?.verdict == .requestChanges && asked.since == .count(1))
    }

    // Somebody else wants changes in the newest commit, and hasn't been asked to look again.
    @Test(arguments: ["User", "Bot", "asked again", "older commit"])
    func aReviewedPRSaysWhoElseWantsChanges(_ what: String) throws {
        let data = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 306) { node in
                node["latestOpinionatedReviews"] = [
                    "nodes": [
                        [
                            "id": "PRR_b", "state": "CHANGES_REQUESTED",
                            "submittedAt": "2026-12-06T07:00:00Z",
                            "author": [
                                "login": "user-b", "__typename": what == "Bot" ? "Bot" : "User",
                            ],
                            "commit": [
                                "oid": what == "older commit" ? oid(306, 1) : node["headRefOid"]
                            ],
                        ] as [String: Any]
                    ]
                ]
                guard what == "asked again" else { return }
                node["reviewRequests"] = [
                    "nodes": [["requestedReviewer": ["__typename": "User", "login": "user-b"]]]
                ]
            }
        }
        let changes = try reviewed(decoded(data).reviewed, 306).changes
        let time = try time("2026-12-06T07:00:00Z")
        expectEqual(changes, what == "User" ? ChangesWanted(by: "user-b", at: time) : nil)
    }

    // Bifrost works out from it what a review on github.com was about, and a PR lacks nothing else
    // without it.
    @Test func bothListsReadTheTarget() throws {
        let tip = oid(301, 9)
        let data = try FixtureFiles.edited("poll-reviewed") { root in
            for (list, number) in [("reviewed", 301), ("toReview", 306)] {
                editPR(&root, list: list, number: number) { node in
                    node["baseRefName"] = "main"
                    node["baseRefOid"] = tip
                }
            }
        }
        let answer = try decoded(data)
        let target = PRTarget(
            name: try #require(BranchName("main")), tip: try #require(CommitID(tip)))
        try expectEqual(reviewed(answer.reviewed, 301).target, target)
        #expect(try reviewed(answer.reviewed, 304).target == nil)
        expectEqual(answer.toReview.first?.target, target)
        #expect(answer.faults.isEmpty)
    }

    @Test func aCommentAfterAnApprovalKeepsTheApproval() throws {
        let pr = try reviewed(decoded(FixtureFiles.data("poll-reviewed")).reviewed, 304)
        // The verdict is the approval, and the time and commit are the comment's, on the head.
        let review = YourReview(
            verdict: .approve, at: try time("2026-12-04T15:00:00Z"), commit: oid(304, 2))
        expectEqual(pr.yours, review)
        #expect(pr.since == .none)
    }

    @Test func aCommentOnlyReviewIsCommented() throws {
        let pr = try reviewed(decoded(FixtureFiles.data("poll-reviewed")).reviewed, 303)
        // Another reviewer's approval doesn't make it yours.
        let review = YourReview(
            verdict: .comment, at: try time("2026-12-03T11:00:00Z"), commit: oid(303, 1))
        expectEqual(pr.yours, review)
        #expect(pr.since == .none)
        // A pending review isn't submitted, so with only that there's no review of yours.
        let pending = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 303) { node in
                node["latestReviews"] = [
                    "nodes": [
                        [
                            "author": ["login": "viewer-a"], "state": "PENDING",
                            "submittedAt": NSNull(), "commit": ["oid": oid(303, 1)],
                        ]
                    ]
                ]
            }
        }
        let unsent = try reviewed(decoded(pending).reviewed, 303)
        #expect(unsent.yours == nil && unsent.since == .none)
    }

    @Test func aDismissedReviewIsMarkedDismissed() throws {
        let pr = try reviewed(decoded(FixtureFiles.data("poll-reviewed")).reviewed, 305)
        let review = YourReview(
            verdict: .comment, at: try time("2026-12-02T12:00:00Z"), commit: oid(305, 1),
            isDismissed: true)
        expectEqual(pr.yours, review)
        expectEqual(pr.since, .count(1))
        // Your next approval stands again, and a comment after the dismissal changes nothing.
        func yours(_ next: ReviewState) throws -> YourReview? {
            YourReview([
                ViewerOpinion(state: .dismissed, commit: nil, submittedAt: review.at),
                ViewerOpinion(state: next, commit: nil, submittedAt: review.at + 60),
            ])
        }
        let approved = try #require(try yours(.approved))
        #expect(approved.verdict == .approve && !approved.isDismissed)
        let commented = try #require(try yours(.commented))
        #expect(commented.verdict == .comment && commented.isDismissed)
    }

    @Test func aHeadWithoutYourCommitGivesUnknownCommits() throws {
        // 302 was rewritten after your change request, so its commits don't hold yours.
        let pr = try reviewed(decoded(FixtureFiles.data("poll-reviewed")).reviewed, 302)
        #expect(pr.yours?.verdict == .requestChanges && pr.since == .unknown)
        // More than 20 commits after yours, or a list Bifrost can't read, are unknown too.
        let busy = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 301) { node in
                let newer = (0..<20).map { String(repeating: "e\($0 % 10)", count: 20) }
                node["recentCommits"] = ["nodes": newer.map { ["commit": ["oid": $0]] }]
                node["headRefOid"] = newer.last
            }
            editPR(&root, list: "reviewed", number: 305) { $0["recentCommits"] = NSNull() }
        }
        let answer = try decoded(busy)
        try expectEqual(reviewed(answer.reviewed, 301).since, .unknown)
        try expectEqual(reviewed(answer.reviewed, 305).since, .unknown)
        // A review on the head needs no list.
        let onHead = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 304) { $0["recentCommits"] = NSNull() }
        }
        #expect(try reviewed(decoded(onHead).reviewed, 304).since == .none)
    }

    @Test func aMergedAndAClosedPRReadTheirClosure() throws {
        let answer = try decoded(FixtureFiles.data("poll-reviewed"))
        let merged = try reviewed(answer.closed, 307)
        #expect(try merged.closure == .merged && merged.closedAt == time("2026-12-05T16:00:00Z"))
        #expect(merged.yours?.verdict == .approve && merged.since == .none)
        let closed = try reviewed(answer.closed, 308)
        #expect(try closed.closure == .closed && closed.closedAt == time("2026-12-06T10:00:00Z"))
        #expect(closed.yours?.verdict == .comment && closed.since == .count(1))
        // A merge takes its time from mergedAt.
        let later = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "closed", number: 307) { $0["closedAt"] = "2026-12-05T17:00:00Z" }
        }
        let mergedAt = try time("2026-12-05T16:00:00Z")
        try expectEqual(reviewed(decoded(later).closed, 307).closedAt, mergedAt)
        // An open PR has neither.
        #expect(answer.reviewed.allSatisfy { $0.closure == nil && $0.closedAt == nil })
    }

    @Test func aMissingReviewedSearchIsCutAndTheRestStays() throws {
        var missing = try #require(
            JSONSerialization.jsonObject(with: withSearch("reviewed", nil)) as? [String: Any])
        missing["errors"] = [["message": "Something went wrong."]]
        let answer = try decoded(JSONSerialization.data(withJSONObject: missing))
        #expect(answer.reviewed.isEmpty && answer.reviewedCut)
        expectEqual(answer.faults, [.reviewed])
        expectEqual(answer.errors, ["Something went wrong."])
        #expect(answer.toReview.count == 1 && answer.closed.count == 2)
        #expect(!answer.toReviewCut && !answer.mineCut && !answer.closedCut)
        // A closed search of the wrong type reads the same way.
        let odd = try decoded(withSearch("closed", "none"))
        #expect(odd.closed.isEmpty && odd.closedCut && odd.faults == [.closed])
        #expect(odd.reviewed.count == 6 && !odd.reviewedCut)
        // The rule for For review and My PRs stays: with errors, either one missing fails.
        var noMine = try #require(
            JSONSerialization.jsonObject(with: withSearch("mine", nil)) as? [String: Any])
        noMine["errors"] = [["message": "Something went wrong."]]
        let refused = PollAnswer.decode(try JSONSerialization.data(withJSONObject: noMine))
        expectEqual(refused, .failure(.refused("Something went wrong.")))
    }

    @Test func anUnreadLatestReviewsListKeepsTheVerdict() throws {
        let data = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 304) { $0["latestReviews"] = NSNull() }
            editPR(&root, list: "reviewed", number: 303) { $0["latestReviews"] = ["nodes": 5] }
        }
        let answer = try decoded(data)
        expectEqual(answer.faults, [.latestReviews])
        // The approval stays, from the opinions alone, and the commits since count from it.
        let approved = try reviewed(answer.reviewed, 304)
        let approval = YourReview(
            verdict: .approve, at: try time("2026-12-01T08:00:00Z"), commit: oid(304, 1))
        expectEqual(approved.yours, approval)
        expectEqual(approved.since, .count(1))
        // A comment-only review is only in that list, so the PR has no review of yours.
        let commented = try reviewed(answer.reviewed, 303)
        #expect(commented.yours == nil && commented.since == .none)
        // An unread opinions list is logged too, and the latest review then gives the verdict.
        let noOpinions = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "reviewed", number: 301) { $0["latestOpinionatedReviews"] = nil }
        }
        let other = try decoded(noOpinions)
        expectEqual(other.faults, [.opinions])
        try expectEqual(reviewed(other.reviewed, 301).yours?.verdict, .approve)
    }

    @Test func aClosedPRThatIsNeitherMergedNorClosedIsLeftOut() throws {
        let data = try FixtureFiles.edited("poll-reviewed") { root in
            editPR(&root, list: "closed", number: 308) { $0["state"] = "OPEN" }
        }
        let answer = try decoded(data)
        expectEqual(answer.closed.map(\.key.number), [307])
        #expect(answer.faults == [.state] && answer.dropped == 1)
        // An open PR has no closure and that's fine in the reviewed search.
        expectEqual(answer.reviewed.count, 6)
    }

    // An error inside a new search goes in reviewedErrors, so the poll still treats For review
    // and My PRs as whole, and drops a request that they've left out for a day.
    @Test func anErrorOnTheReviewedSearchLeavesTheOldListsWhole() throws {
        var root = try #require(
            JSONSerialization.jsonObject(with: withSearch("reviewed", nil)) as? [String: Any])
        root["errors"] = [
            ["message": "The reviewed search timed out.", "path": ["reviewed"]],
            ["message": "A closed PR failed.", "path": ["closed", "nodes", 1, "commits"]],
        ]
        let answer = try decoded(JSONSerialization.data(withJSONObject: root))
        #expect(answer.errors.isEmpty)
        expectEqual(
            answer.reviewedErrors, ["The reviewed search timed out.", "A closed PR failed."])
        #expect(answer.reviewed.isEmpty && answer.reviewedCut && answer.faults == [.reviewed])

        var state = ReviewsState()
        state.turnedOnAt = try time("2026-12-01T00:00:00Z")
        let gone = try #require(PRKey(text: "owner-a/repo-d#399"))
        let seen = RequestMark(firstSeen: try time("2026-12-02T00:00:00Z"), baseline: true)
        state.requests[gone] = seen
        // The time counts from here, which an answer with holes in it doesn't start.
        let missed = try time("2026-12-07T12:00:00Z")
        state.recordPoll(answer, now: missed)
        expectEqual(state.requests[gone]?.missingSince, missed)
        state.recordPoll(answer, now: try time("2026-12-08T12:00:00Z"))
        #expect(state.requests[gone] == nil)
        expectEqual(state.requests.keys.map(\.number), [306])

        // An error on an old search, with no path or with a path Bifrost can't read still counts.
        root["errors"] = [
            ["message": "A To review PR failed.", "path": ["toReview", "nodes", 0]],
            ["message": "Something went wrong."],
            ["message": "An odd path.", "path": "reviewed"],
            ["message": "A numbered path.", "path": [0, "reviewed"]],
        ]
        let old = try decoded(JSONSerialization.data(withJSONObject: root))
        expectEqual(
            old.errors,
            [
                "A To review PR failed.", "Something went wrong.", "An odd path.",
                "A numbered path.",
            ])
        #expect(old.reviewedErrors.isEmpty)
        var kept = ReviewsState()
        kept.turnedOnAt = try time("2026-12-01T00:00:00Z")
        kept.requests[gone] = seen
        kept.recordPoll(old, now: try time("2026-12-07T12:00:00Z"))
        expectEqual(kept.requests[gone], seen)
        // An answer refused for a missing list still names the first error, wherever it is.
        var noMine = root
        var body = noMine["data"] as? [String: Any] ?? [:]
        body["mine"] = nil
        noMine["data"] = body
        noMine["errors"] = [["message": "The reviewed search failed.", "path": ["reviewed"]]]
        let refused = PollAnswer.decode(try JSONSerialization.data(withJSONObject: noMine))
        expectEqual(refused, .failure(.refused("The reviewed search failed.")))
    }

    @Test func theExistingFixturesGainNoFaults() throws {
        let new: Set<WireFault> = [.reviewed, .closed, .latestReviews]
        for name in ["poll-basic", "poll-mine-health", "poll-truncated"] {
            let answer = try decoded(FixtureFiles.data(name))
            #expect(answer.reviewed.isEmpty && answer.closed.isEmpty, "\(name)")
            #expect(!answer.reviewedCut && !answer.closedCut, "\(name)")
            #expect(!answer.faults.contains(where: new.contains), "\(name)")
        }
        #expect(try decoded(FixtureFiles.data("poll-mine-health")).faults.isEmpty)
    }
}
