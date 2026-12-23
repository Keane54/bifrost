// Update branch on FakeGitHub (docs/behaviour/reviews.md, "Updating a branch"): when it's offered,
// what stops it between the sheet and the write, and what the branch says afterwards. No test
// reaches GitHub, so they show what Bifrost does with an answer and not which one GitHub gives.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private func hex(_ character: Character) -> String { String(repeating: character, count: 40) }

// The PR on GitHub. a is the commit on the screen, d the newest one of main, and e the merge of
// the two.
private struct Branch {
    var head: Character = "a"
    var target = "main"
    var fields: [String: Any] = [:]
    var approvers = ["reviewer-b"]
    // Each commit with its parents.
    var commits: [(id: Character, parents: String, author: String)] = [("a", "0", "viewer-a")]

    var updated: Branch { with("e", "ad", by: "viewer-a") }

    func with(_ id: Character, _ parents: String, by author: String) -> Branch {
        var branch = self
        branch.head = id
        branch.commits.append((id, parents, author))
        return branch
    }

    func answer() throws -> Data {
        var pull: [String: Any] = [
            "id": "PR_1", "state": "OPEN", "viewerDidAuthor": true, "headRefOid": hex(head),
            "headRefName": "topic", "baseRefName": target, "mergeable": "MERGEABLE",
            "mergeStateStatus": "BEHIND", "isMergeQueueEnabled": false,
            "viewerCanUpdateBranch": true, "stack": NSNull(),
            "approvals": [
                "nodes": approvers.map { ["state": "APPROVED", "author": ["login": $0]] }
                    + [["state": "CHANGES_REQUESTED", "author": ["login": "reviewer-c"]]]
            ],
            "commits": [
                "nodes": commits.map { commit in
                    [
                        "commit": [
                            "oid": hex(commit.id),
                            "parents": ["nodes": commit.parents.map { ["oid": hex($0)] }],
                            "author": ["user": ["login": commit.author]],
                        ]
                    ]
                }
            ],
        ]
        pull.merge(fields) { $1 }
        return try JSONSerialization.data(
            withJSONObject: ["data": ["repository": ["pullRequest": pull]]])
    }

    func read() throws -> BranchNow { try BranchNow.decode(answer()).get() }
}

@MainActor
private final class Fixture {
    let github = FakeGitHub()
    let lines = Recorder<String>()
    let polls = Recorder<Bool>()
    let pr: PRKey
    var time = Rows.now
    var busy = false
    private(set) lazy var flow = BranchFlow(
        github: GitHubClient(access: github), busy: { [unowned self] _ in busy },
        ended: { [polls] in polls.record(true) }, eventLine: { [lines] in lines.record($0) },
        now: { [unowned self] in time })

    init(_ branch: Branch = Branch()) throws {
        pr = try Rows.key("Owner-A/Repo-A#7")
        try show(branch)
    }

    func show(_ branch: Branch) throws {
        github.answers[BranchQueries.nowName] = .success(try branch.answer())
    }

    // GitHub's answer to the write, with what the branch is after it.
    func answer(_ answer: Result<Data, GitHubError>, then branch: Branch) throws {
        let after = try branch.answer()
        github.answers["updatePullRequestBranch"] = answer
        github.onWrite = { [github] _ in
            github.answers[BranchQueries.nowName] = .success(after)
        }
    }

    func click(on shown: Branch = Branch()) async throws -> UpdateResult? {
        await flow.update(pr, try shown.read(), click: UserClick())
        return flow.results[pr]
    }

    var writes: Int {
        github.calls.count { if case .write = $0 { true } else { false } }
    }

    // A good poll that long after now.
    func poll(_ seconds: Double) async {
        time = Rows.now.addingTimeInterval(seconds)
        await flow.check()
    }
}

private let took = Result<Data, GitHubError>.success(
    Data(#"{"data":{"updatePullRequestBranch":{"pullRequest":{"id":"PR_1"}}}}"#.utf8))

@MainActor
@Suite("Update branch", .testTimeLimit)
struct BranchFlowTests {
    private func updated() throws -> UpdateResult {
        .updated(target: "main", from: try Rows.commit("a"), to: try Rows.commit("e"))
    }

    // It's offered on your own open PR when GitHub says the branch can be updated. Everything else
    // has its reason, and what GitHub hasn't worked out yet is one too.
    @Test func whenItIsOffered() throws {
        let now = try Branch(target: "topic-below").read()
        #expect(now.hold == nil && now.isRequired && now.approvers == ["reviewer-b"])
        #expect(now.target == "topic-below" && now.branch == "topic")
        let cases: [(String, Any, UpdateHold?)] = [
            ("mergeStateStatus", "BLOCKED", nil),
            ("state", "MERGED", .closed), ("viewerDidAuthor", false, .notYours),
            ("mergeable", "CONFLICTING", .conflicts("main")),
            ("mergeStateStatus", "DIRTY", .conflicts("main")),
            ("isMergeQueueEnabled", true, .queue("main")),
            ("stack", ["baseRefName": "main"], .stack),
            ("viewerCanUpdateBranch", false, .unavailable), ("mergeable", "UNKNOWN", .checking),
        ]
        for (field, value, hold) in cases {
            let now = try Branch(fields: [field: value]).read()
            #expect(now.hold == hold, "\(field)")
            #expect(!now.isRequired || field != "mergeStateStatus")
        }
        for field in ["viewerCanUpdateBranch", "isMergeQueueEnabled", "stack", "approvals"] {
            let whole = try JSONDecoder().decode(JSONValue.self, from: Branch().answer())
            var pull = try #require(
                whole.object?["data"]?.object?["repository"]?.object?["pullRequest"]?.object)
            pull[field] = nil
            let cut: JSONValue = ["data": ["repository": ["pullRequest": .object(pull)]]]
            #expect(BranchNow.decode(try JSONEncoder().encode(cut)) == .failure(.badAnswer))
        }
    }

    // One click, one write with the commit on the screen, and the branch says it's there.
    @Test func oneClickUpdatesTheBranch() async throws {
        let f = try Fixture()
        try f.answer(took, then: Branch().updated)
        #expect(try await f.click() == updated())
        let write = GitHubWrite.updateBranch(
            pr: try Rows.node("PR_1"), head: try Rows.commit("a"), click: UserClick())
        let read = FakeGitHub.Call.read(BranchQueries.nowName)
        #expect(f.github.calls == [read, .write(write), read])
        #expect(f.lines.values == ["Reviews: Updated Owner-A/Repo-A#7 with main."])
        #expect(f.polls.values.count == 1 && f.flow.running.isEmpty)
        await f.poll(60)
        #expect(f.github.calls.count == 3)
    }

    // What changed while the sheet was open stops it before the write: a push, another target,
    // conflicts, and an approval that the sheet didn't name.
    @Test func whatChangedWhileTheSheetWasOpenSendsNothing() async throws {
        let changed: [(Branch, UpdateHold)] = [
            (Branch().with("b", "a", by: "reviewer-b"), .pushed(by: "reviewer-b")),
            (Branch(target: "develop"), .target("develop")),
            (Branch(fields: ["mergeable": "CONFLICTING"]), .conflicts("main")),
            (Branch(approvers: ["reviewer-b", "reviewer-d"]), .approved("reviewer-d")),
        ]
        for (branch, hold) in changed {
            let f = try Fixture(branch)
            #expect(try await f.click() == .held(hold))
            #expect(f.writes == 0)
        }
        let f = try Fixture()
        f.github.answers[BranchQueries.nowName] = .failure(.timedOut)
        #expect(try await f.click() == .failed(.timedOut))
        #expect(f.writes == 0)
    }

    // Nothing goes while Bifrost works on the PR, also when that starts during the read, and a
    // second click during the first does nothing.
    @Test func ownWorkAndASecondClickSendNothing() async throws {
        let f = try Fixture()
        f.busy = true
        #expect(try await f.click() == .held(.busy))
        #expect(f.github.calls.isEmpty)
        f.busy = false
        f.github.onRead = { [unowned f] _ in f.busy = true }
        #expect(try await f.click() == .held(.busy))
        #expect(f.writes == 0)
        f.github.onRead = nil
        f.busy = false
        f.github.answers["updatePullRequestBranch"] = took
        let shown = try Branch().read()
        f.github.onWrite = { [unowned f] _ in
            await f.flow.update(f.pr, shown, click: UserClick())
        }
        _ = try await f.click()
        #expect(f.writes == 1)
    }

    // A refusal says why in GitHub's words, such as for a workflow file, and nothing is looked for.
    // When the branch has moved on by then, somebody pushed in the moment before the write.
    @Test func aRefusalAndAPushInBetweenAreTwoThings() async throws {
        let f = try Fixture()
        let refused = GitHubError.refused("refusing to allow an OAuth App to update workflow")
        try f.answer(.failure(refused), then: Branch())
        #expect(try await f.click() == .failed(refused))
        await f.poll(60)
        #expect(f.github.calls.count == 3 && f.flow.results[f.pr] == .failed(refused))

        try f.answer(.failure(refused), then: Branch().with("b", "a", by: "reviewer-b"))
        #expect(try await f.click() == .pushedFirst(by: "reviewer-b"))
        #expect(f.lines.values.isEmpty)
    }

    // An answer that got lost, or a yes that the branch doesn't show yet, is looked for and never
    // sent again. It ends when the branch has it, also below a later push, or when nothing has
    // come for half a minute. Anything else on the branch may have it or not, and nobody's told
    // that it wasn't updated.
    @Test func oneInDoubtIsLookedForAndNeverRepeated() async throws {
        let ends: [(Branch, UpdateResult)] = [
            (Branch().updated, try updated()),
            (Branch().updated.with("f", "e", by: "reviewer-b"), try updated()),
            (Branch().with("b", "a", by: "reviewer-b"), .cannotTell),
            (Branch().with("e", "da", by: "viewer-a"), .cannotTell),
            (Branch(target: "develop").updated, .cannotTell),
            // GitHub never lists the new commit.
            (Branch(head: "b"), .cannotTell),
            // The merge of another branch, whose own commit is in the PR too.
            (
                Branch().with("c", "0", by: "reviewer-b").with("f", "ac", by: "reviewer-b"),
                .cannotTell
            ),
        ]
        for answer in [took, .failure(.timedOut), .failure(.unknownOutcome(""))] {
            for (branch, end) in ends {
                let f = try Fixture()
                try f.answer(answer, then: Branch())
                #expect(try await f.click() == .notConfirmed)
                await f.poll(10)
                #expect(f.flow.results[f.pr] == .notConfirmed)
                // GitHub names the new commit and doesn't list it yet.
                try f.show(Branch(head: branch.head))
                await f.poll(20)
                f.github.answers[BranchQueries.nowName] = .failure(.timedOut)
                await f.poll(70)
                #expect(f.flow.results[f.pr] == .notConfirmed)
                try f.show(branch)
                await f.poll(80)
                #expect(f.flow.results[f.pr] == end && f.writes == 1)
            }
            let f = try Fixture()
            try f.answer(answer, then: Branch())
            _ = try await f.click()
            await f.poll(30)
            #expect(f.flow.results[f.pr] == .notThere && f.writes == 1)
            let reads = f.github.calls.count
            await f.poll(90)
            #expect(f.github.calls.count == reads)
        }
    }

    // Two calls could make two merges, so a click while one is in doubt only looks. Once the branch
    // hasn't changed for half a minute, the next one sends again.
    @Test func aClickWhileOneIsInDoubtOnlyLooks() async throws {
        let f = try Fixture()
        try f.answer(.failure(.timedOut), then: Branch())
        #expect(try await f.click() == .notConfirmed)
        f.time = Rows.now.addingTimeInterval(10)
        #expect(try await f.click() == .notConfirmed)
        f.time = Rows.now.addingTimeInterval(40)
        #expect(try await f.click() == .notThere)
        #expect(f.writes == 1)
        try f.answer(took, then: Branch().updated)
        #expect(try await f.click() == updated())
        #expect(f.writes == 2)
    }

    // Another click after a lost answer finds that the first one worked, also after a restart, and
    // doesn't update twice.
    @Test(arguments: [false, true]) func aSecondClickFindsTheFirst(_ restart: Bool) async throws {
        var f = try Fixture()
        try f.answer(.failure(.timedOut), then: Branch())
        #expect(try await f.click() == .notConfirmed)
        let first = f.writes
        if restart { f = try Fixture() }
        try f.show(Branch().updated)
        #expect(try await f.click() == updated())
        #expect(f.writes == (restart ? 0 : first) && f.lines.values.count == (restart ? 0 : 1))
    }

    // The commits that come in are asked for from the PR's side, with the target's owner, as the
    // branch can be in a fork.
    @Test func theSheetListsWhatComesIn() async throws {
        let github = FakeGitHub()
        let asked = Recorder<GraphQLValue?>()
        let text =
            #"{"data":{"repository":{"pullRequest":{"headRef":{"compare":{"aheadBy":14,"#
            + #""commits":{"nodes":[{"oid":"\#(hex("d"))","messageHeadline":"Fix it","#
            + #""author":{"name":"Reviewer B"}}]}}}}}}}"#
        github.onQuery = { query in
            asked.record(query.variables["target"])
            return .success(Data(text.utf8))
        }
        let incoming = try await BranchQueries.incoming(
            Rows.key("Owner-A/Repo-A#7"), from: "main", on: GitHubClient(access: github))
        #expect(incoming.count == 14 && incoming.commits.map(\.headline) == ["Fix it"])
        #expect(asked.values == [.string("Owner-A:main")])
    }
}
