// The closed set of GitHub writes (docs/behaviour/reviews.md, "Safety"). Each case builds the argv
// and the stdin of one gh call. The tests read both, so a new case or a changed text that names
// another mutation fails here.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let head = "f7698d38614ba22b41f996fab73124361d2fe389"

// The 11 mutations that Bifrost may send. Only the Merge button's write merges a PR and only Update
// branch's updates one, each with the click of the user. So do Ready for review and the edit or
// the delete of a comment of your own.
private let allowed: Set<String> = [
    "addPullRequestReviewThreadReply", "resolveReviewThread", "addComment", "requestReviews",
    "createCommitOnBranch", "addPullRequestReview", "mergePullRequest", "updatePullRequestBranch",
    "markPullRequestReadyForReview", "updatePullRequestReviewComment",
    "deletePullRequestReviewComment",
]

// The mutations that Bifrost never sends: they merge in another way (auto-merge, the merge queue,
// a branch merge or a revert), dismiss, unresolve, close, reopen or edit a PR, a ref or the
// comment of another person, or they add to, edit or submit a pending review.
private let never: Set<String> = [
    "dismissPullRequestReview", "enablePullRequestAutoMerge", "enqueuePullRequest", "mergeBranch",
    "revertPullRequest",
    "unresolveReviewThread", "deleteIssueComment", "updateIssueComment", "minimizeComment",
    "closePullRequest", "reopenPullRequest", "updatePullRequest",
    "convertPullRequestToDraft", "requestReviewsByLogin",
    "createRef", "updateRef", "deleteRef",
    "addPullRequestReviewThread", "addPullRequestReviewComment", "updatePullRequestReview",
    "submitPullRequestReview", "deletePullRequestReview",
]

private func node(_ text: String) throws -> NodeID { try #require(NodeID(text)) }
private func commit() throws -> CommitID { try #require(CommitID(head)) }

private func repo() throws -> RepoName { try #require(RepoName("Owner-A/Repo-A")) }

private func consent() throws -> CIConsent {
    var state = ReviewsState()
    state.consentToCIFix()
    return try #require(state.ciConsent(true))
}

private let comment = DraftComment(path: "src/a.swift", line: 12, side: .right, body: "Nit.")

private func signedCommit() throws -> SignedCommit {
    SignedCommit(
        repo: try #require(RepoName("Owner-A/Repo-A")),
        branch: try #require(BranchName("fix/thing")), expectedHead: try commit(),
        headline: "Fix the thing", body: "The body.",
        changes: [
            FileChange(path: "src/a.swift", contents: Data("let a = 1\n".utf8)),
            FileChange(path: "old.txt", contents: nil),
        ])
}

// One sample of each case.
private func samples() throws -> [GitHubWrite] {
    let click = UserClick()
    return [
        .replyToThread(thread: try node("PRRT_1"), body: "Fixed by f7698d3"),
        .resolveThread(try node("PRRT_1")),
        .addPRComment(pr: try node("PR_1"), body: "> A request\n\nDone."),
        .requestReviews(pr: try node("PR_1"), users: [try node("U_1"), try node("U_2")]),
        .createSignedCommit(try signedCommit()),
        .approveCommit(pr: try node("PR_1"), commit: try commit(), click: click),
        .reviewCommit(
            pr: try node("PR_1"), commit: try commit(), event: .approve, body: "Summary.",
            threads: [comment], click: click),
        .reviewCommit(
            pr: try node("PR_1"), commit: try commit(), event: .comment, body: "", threads: [],
            click: click),
        .reviewCommit(
            pr: try node("PR_1"), commit: try commit(), event: .requestChanges, body: "Summary.",
            threads: [], click: click),
        .rerunFailedJobs(try repo(), try #require(RunID(55)), by: .setting(try consent())),
        .mergePR(pr: try node("PR_1"), head: try commit(), method: .squash, click: click),
        .updateBranch(pr: try node("PR_1"), head: try commit(), click: click),
        .readyForReview(pr: try node("PR_1"), click: click),
        .editComment(try node("PRRC_1"), body: "Other words.", click: click),
        .deleteComment(try node("PRRC_1"), click: click),
    ]
}

// The name of each case. The switch has no default, so a new case does not compile until it gets
// a name here and a sample above.
private func caseName(_ write: GitHubWrite) -> String {
    switch write {
    case .replyToThread: "replyToThread"
    case .resolveThread: "resolveThread"
    case .addPRComment: "addPRComment"
    case .requestReviews: "requestReviews"
    case .createSignedCommit: "createSignedCommit"
    case .approveCommit: "approveCommit"
    case .reviewCommit: "reviewCommit"
    case .rerunFailedJobs: "rerunFailedJobs"
    case .mergePR: "mergePR"
    case .updateBranch: "updateBranch"
    case .readyForReview: "readyForReview"
    case .editComment: "editComment"
    case .deleteComment: "deleteComment"
    }
}

// The JSON on the stdin of gh.
private func stdin(_ write: GitHubWrite) throws -> [String: JSONValue] {
    try #require(try JSONDecoder().decode(JSONValue.self, from: write.input).object)
}

// The GraphQL text of a write.
private func query(_ write: GitHubWrite) throws -> String {
    try #require(try stdin(write)["query"]?.string)
}

// The variables of a write.
private func variables(_ write: GitHubWrite) throws -> [String: JSONValue] {
    try #require(try stdin(write)["variables"]?.object)
}

// The GraphQL names of a text: each run of letters, digits and "_".
private func names(_ text: String) -> [String] {
    text.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")) }.map(String.init)
}

@Suite("the GitHub writes", .testTimeLimit)
struct GitHubWriteTests {
    // Bifrost Inside can't write, whatever the rest of the app asks for: gh never starts, and the
    // error says GitHub can't have changed.
    @Test func noKindOfWriteLeavesBifrostInside() async throws {
        let base = FakeRunner(ExecResult(.exited(0), stdout: "{}"))
        let folder = URL(filePath: "/nonexistent-bifrost-test/reviews")
        let gh = GHRunner(
            gh: GHCommand(
                path: "gh", environment: [:], folder: folder,
                runner: ReadOnlyRunner(base, in: folder, refused: { _, _ in })))
        for write in try samples() {
            await #expect(throws: GitHubError.readOnly, "\(caseName(write))") {
                _ = try await gh.write(write)
            }
        }
        #expect(base.commands.isEmpty)
        #expect(!GitHubError.readOnly.writeMayHaveHappened)
    }

    // Each kind of write, once to the trial's own pull request and once to another one, with the
    // fake gh, which keeps what it gets. Only what the trial needs arrives, and only for its own.
    @Test(.tags(.realProcess)) func theTrialBuildWritesToItsOnePullRequest() async throws {
        let home = try TemporaryFolder()
        defer { home.remove() }
        func put(_ text: String, _ name: String) throws {
            try text.write(toFile: home.appending(name), atomically: true, encoding: .utf8)
        }
        try put("{}", "fake-reviews-writes.json")
        let trial = TrialWrites(try #require(PRKey(text: "Owner-A/Repo-A#7")))
        let gh = GHRunner(
            gh: GHCommand(
                path: try Repo.fakeGh(),
                environment: [
                    "PATH": "/usr/bin:/bin", "HOME": home.path, "BIFROST_TEST_HOME": home.path,
                ], folder: home.url,
                runner: ReadOnlyRunner(
                    ProcessRunner(), in: home.url, writes: trial, refused: { _, _ in })))
        var arrived: [String] = []
        for write in try samples() {
            let (type, isAllowed) =
                switch write {
                case .replyToThread, .resolveThread: ("PullRequestReviewThread", true)
                case .editComment, .deleteComment: ("PullRequestReviewComment", true)
                case .updateBranch, .readyForReview: ("PullRequest", true)
                case .reviewCommit(_, _, let event, _, _, _): ("PullRequest", event == .comment)
                case .addPRComment, .requestReviews, .createSignedCommit, .approveCommit,
                    .rerunFailedJobs, .mergePR:
                    ("PullRequest", false)
                }
            for number in [8, 7] {
                let answer = TrialAnswer(type: type).with("number", .int(number))
                try put(answer.text, "fake-trial-target.json")
                let isSent = (try? await gh.write(write)) != nil
                expectEqual(isSent, (isAllowed && number == 7), "\(caseName(write)) to \(number)")
            }
            if isAllowed { arrived.append(String(decoding: write.input, as: UTF8.self)) }
        }
        let kept = try String(contentsOfFile: home.appending("gh-writes.jsonl"), encoding: .utf8)
        expectEqual(arrived.count, 7)
        expectEqual(
            kept.split(separator: "\n").map(String.init),
            arrived.map {
                #"{"args":["api","graphql","--input","-"],"input":"# + $0 + "}"
            })
    }

    @Test func eachWriteNamesOnlyItsOwnMutation() throws {
        let writes = try samples()
        expectEqual(Set(writes.map(caseName)).count, 13)
        for write in writes {
            guard let mutation = write.mutation else {
                expectEqual(caseName(write), "rerunFailedJobs")
                #expect(try stdin(write)["query"] == nil)
                #expect(!write.arguments.contains("graphql"))
                continue
            }
            expectEqual(write.arguments, ["api", "graphql", "--input", "-"])
            let words = names(try query(write))
            expectEqual(words.filter { $0 == "mutation" }.count, 1, "\(caseName(write))")
            let named = Set(words).intersection(allowed.union(never))
            expectEqual(named, [mutation], "\(caseName(write))")
        }
        expectEqual(Set(writes.compactMap(\.mutation)), allowed)
    }

    // Each names one node and nothing else that GitHub could change.
    @Test func theSmallChangesNameOneThing() throws {
        let click = UserClick()
        let ready = GitHubWrite.readyForReview(pr: try node("PR_1"), click: click)
        try expectEqual(variables(ready), ["pr": "PR_1"])
        #expect(try query(ready).contains("(input: { pullRequestId: $pr })"))
        let edit = GitHubWrite.editComment(try node("PRRC_1"), body: "\"Hi\"\n", click: click)
        try expectEqual(variables(edit), ["comment": "PRRC_1", "body": "\"Hi\"\n"])
        #expect(try query(edit).contains("pullRequestReviewCommentId: $comment, body: $body"))
        let delete = GitHubWrite.deleteComment(try node("PRRC_1"), click: click)
        try expectEqual(variables(delete), ["comment": "PRRC_1"])
        #expect(try query(delete).contains("(input: { id: $comment })"))
    }

    @Test func onlyAConsentingStateMakesTheProof() throws {
        var state = ReviewsState()
        #expect(state.ciConsent(true) == nil)
        state.consentToCIFix()
        #expect(state.ciConsent(false) == nil)
        #expect(state.ciConsent(true) != nil)
        let write = GitHubWrite.rerunFailedJobs(
            try repo(), try #require(RunID(55)),
            by: .setting(try #require(state.ciConsent(true))))
        #expect(write.mutation == nil)
        expectEqual(
            write.arguments,
            [
                "api", "--method", "POST", "repos/Owner-A/Repo-A/actions/runs/55/rerun-failed-jobs",
                "--input", "-",
            ])
        expectEqual(write.input, Data("{}".utf8))
    }

    // Only the merge of the Merge button merges, and no write dismisses, unresolves or closes.
    @Test func onlyTheMergeWriteMergesAndNoneDismissesUnresolvesOrCloses() throws {
        for write in try samples() {
            let text = write.arguments.joined(separator: " ")
                + String(decoding: write.input, as: UTF8.self)
            let found = Set(names(text)).intersection(never.union(["DISMISS", "merge", "force"]))
            #expect(found.isEmpty, "\(caseName(write)): \(found)")
            let merges = names(text).contains("mergePullRequest")
            expectEqual(merges, (caseName(write) == "mergePR"), "\(caseName(write))")
        }
    }

    // The merge sends the method the user chose and the head the row showed, which GitHub must
    // still have, so a PR that moved isn't merged. With no message it leaves the headline and the
    // body to GitHub, and it asks for nothing that deletes the branch.
    @Test func theMergeExpectsTheHeadAndKeepsGitHubsMessage() throws {
        for method in MergeMethod.allCases {
            let write = GitHubWrite.mergePR(
                pr: try node("PR_1"), head: try commit(), method: method, click: UserClick())
            expectEqual(write.mutation, "mergePullRequest")
            expectEqual(write.arguments, ["api", "graphql", "--input", "-"])
            try expectEqual(
                variables(write),
                ["pr": "PR_1", "head": .string(head), "method": .string(method.rawValue)])
            let text = try query(write)
            #expect(text.contains("pullRequestId: $pr") && text.contains("expectedHeadOid: $head"))
            #expect(text.contains("mergeMethod: $method"))
            let words = Set(names(text))
            #expect(words.isDisjoint(with: ["commitHeadline", "commitBody", "deleteRef"]))
            #expect(!words.contains(method.rawValue))
        }
        expectEqual(MergeMethod.allCases.map(\.rawValue), ["MERGE", "SQUASH", "REBASE"])
    }

    // Only what the user changed goes along, as it is, and an empty description is one too. What
    // they typed is never in the text of the mutation.
    @Test func theMergeSendsOnlyTheWordsItWasGiven() throws {
        let title = "Say \"hi\" (#12)"
        for (message, given) in [
            (MergeMessage(title: title), ["title": title]),
            (MergeMessage(body: ""), ["body": ""]),
            (MergeMessage(title: title, body: "1\n\n2"), ["title": title, "body": "1\n\n2"]),
        ] {
            let write = GitHubWrite.mergePR(
                pr: try node("PR_1"), head: try commit(), method: .squash, message: message,
                click: UserClick())
            var all: [String: JSONValue] = [
                "pr": "PR_1", "head": .string(head), "method": "SQUASH",
            ]
            all.merge(given.mapValues(JSONValue.string)) { $1 }
            try expectEqual(variables(write), all)
            let text = try query(write)
            expectEqual(text.contains("commitHeadline: $title"), given["title"] != nil)
            expectEqual(text.contains("$title: String!"), given["title"] != nil)
            expectEqual(text.contains("commitBody: $body"), given["body"] != nil)
            expectEqual(text.contains("$body: String!"), given["body"] != nil)
            #expect(!text.contains("hi") && text.contains("expectedHeadOid: $head"))
        }
    }

    // Update branch sends the head that was on the screen, and the text itself says it's a merge.
    // The same mutation can rebase, so no value can say how.
    @Test func theUpdateIsAlwaysAMergeOfTheHeadOnTheScreen() throws {
        let write = GitHubWrite.updateBranch(
            pr: try node("PR_1"), head: try commit(), click: UserClick())
        try expectEqual(variables(write), ["pr": "PR_1", "head": .string(head)])
        let text = try query(write)
        #expect(text.contains("expectedHeadOid: $head, updateMethod: MERGE\n"))
        #expect(!text.uppercased().contains("REBASE"))
    }

    // GitHub keeps a review with no event pending. So every review Bifrost makes says its event,
    // and no write can leave one behind.
    @Test func noWriteLeavesAPendingReview() throws {
        for write in try samples() where try stdin(write)["query"] != nil {
            let text = try query(write)
            expectEqual(text.contains("addPullRequestReview("), text.contains("event: "))
        }
    }

    @Test func eachApprovalHasTheEventApprove() throws {
        let click = UserClick()
        let approvals: [GitHubWrite] = [
            .approveCommit(pr: try node("PR_1"), commit: try commit(), click: click)
        ]
        for write in approvals {
            let text = try query(write)
            #expect(text.contains("event: APPROVE"))
            #expect(!text.contains("$event"))
            #expect(try variables(write)["event"] == nil)
        }
        try expectEqual(
            variables(approvals[0]), ["pr": "PR_1", "commit": .string(head)])
    }

    // A review of the reviewed commit fixes its event in the text of its one mutation. No
    // variable can change the event.
    @Test func aReviewOfACommitFixesItsEventInTheText() throws {
        let events: [(ReviewEvent, String)] = [
            (.approve, "APPROVE"), (.comment, "COMMENT"), (.requestChanges, "REQUEST_CHANGES"),
        ]
        for (event, word) in events {
            let write = GitHubWrite.reviewCommit(
                pr: try node("PR_1"), commit: try commit(), event: event, body: "Summary.",
                threads: [comment], click: UserClick())
            expectEqual(write.mutation, "addPullRequestReview")
            expectEqual(write.arguments, ["api", "graphql", "--input", "-"])
            let text = try query(write)
            let used = Set(names(text)).intersection(["APPROVE", "COMMENT", "REQUEST_CHANGES"])
            expectEqual(used, [word])
            #expect(text.contains("event: \(word)"))
            let named = Set(names(text)).intersection(allowed.union(never))
            expectEqual(named, ["addPullRequestReview"])
            #expect(!text.contains("$event"))
            #expect(try variables(write)["event"] == nil)
        }
        expectEqual(ReviewEvent(DraftEvent.comment), .comment)
        expectEqual(ReviewEvent(DraftEvent.requestChanges), .requestChanges)
    }

    // The review sends a review text and line comments only when it has them. A range comment
    // gives its first line on the side of the comment.
    @Test func aReviewOfACommitSendsOnlyTheTextItHas() throws {
        let bare = GitHubWrite.reviewCommit(
            pr: try node("PR_1"), commit: try commit(), event: .approve, body: " \n ",
            threads: [], click: UserClick())
        try expectEqual(variables(bare), ["pr": "PR_1", "commit": .string(head)])
        let range = DraftComment(
            path: "src/b.swift", line: 12, side: .left, startLine: 10, body: "A range.")
        let full = GitHubWrite.reviewCommit(
            pr: try node("PR_1"), commit: try commit(), event: .comment, body: "Summary.",
            threads: [range, comment], click: UserClick())
        try expectEqual(
            variables(full),
            [
                "pr": "PR_1", "commit": .string(head), "body": "Summary.",
                "threads": [
                    [
                        "path": "src/b.swift", "line": 12, "side": "LEFT", "body": "A range.",
                        "startLine": 10, "startSide": "LEFT",
                    ],
                    ["path": "src/a.swift", "line": 12, "side": "RIGHT", "body": "Nit."],
                ],
            ])
        let text = try query(full)
        #expect(text.contains("body: $body") && text.contains("threads: $threads"))
    }

    // Each write that gives a review asks for GitHub's time for it, and submittedAt reads that
    // time from the answer, so a Reviewed mark never has to take this computer's clock.
    @Test func eachReviewWriteAsksForTheTimeOfItsReview() throws {
        let (click, oid) = (UserClick(), try commit())
        let pr = try node("PR_1")
        let events: [ReviewEvent] = [.approve, .comment, .requestChanges]
        let reviews: [GitHubWrite] =
            [
                .approveCommit(pr: pr, commit: oid, click: click),
            ]
            + events.map {
                .reviewCommit(pr: pr, commit: oid, event: $0, body: "", threads: [], click: click)
            }
        for write in reviews {
            let text = try query(write)
            #expect(text.contains("pullRequestReview { id state submittedAt }"), "\(text)")
            let answer = DraftAnswers.written(
                write, state: "APPROVED", submittedAt: "2026-12-14T10:00:05Z")
            expectEqual(write.submittedAt(answer), Date(timeIntervalSince1970: 1_797_242_405))
            #expect(write.submittedAt(DraftAnswers.written(write, state: "APPROVED")) == nil)
        }
    }

    @Test func theSignedCommitExpectsTheHeadOfTheRound() throws {
        let write = GitHubWrite.createSignedCommit(try signedCommit())
        expectEqual(write.mutation, "createCommitOnBranch")
        let input = try #require(try variables(write)["input"]?.object)
        expectEqual(input["expectedHeadOid"], .string(head))
        expectEqual(
            input["branch"],
            [
                "repositoryNameWithOwner": "Owner-A/Repo-A", "branchName": "fix/thing",
            ])
        expectEqual(input["message"], ["headline": "Fix the thing", "body": "The body."])
        let encoded = Data("let a = 1\n".utf8).base64EncodedString()
        expectEqual(
            input["fileChanges"],
            [
                "additions": [["path": "src/a.swift", "contents": .string(encoded)]],
                "deletions": [["path": "old.txt"]],
            ])
    }

    // The other writes put each value in a variable, never in the text, and take the fields of
    // the GraphQL input that GitHub documents.
    @Test func eachValueGoesInAVariable() throws {
        let writes = try samples()
        try expectEqual(variables(writes[0]), ["thread": "PRRT_1", "body": "Fixed by f7698d3"])
        try expectEqual(variables(writes[1]), ["thread": "PRRT_1"])
        try expectEqual(variables(writes[2]), ["subject": "PR_1", "body": "> A request\n\nDone."])
        try expectEqual(variables(writes[3]), ["pr": "PR_1", "users": ["U_1", "U_2"]])
        #expect(try query(writes[3]).contains("union: true"))
    }
}
