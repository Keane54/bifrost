// Update branch on FakeGitHub (docs/behaviour/reviews.md, "Updating a branch"): when it's offered,
// what stops it between the sheet and the write, and what the branch says afterwards. No test
// reaches GitHub, so they show what Bifrost does with an answer and not which one GitHub gives.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
private final class Fixture {
    let github = FakeGitHub()
    let lines = Recorder<String>()
    let log = TestLog()
    let polls = Recorder<Bool>()
    let pr: PRKey
    var time = Rows.now
    var busy = false
    let turns = PRTurns()
    private(set) lazy var merger = MergeFlow(
        github: GitHubClient(access: github), turns: turns)
    private(set) lazy var flow = makeFlow()

    func makeFlow(sends: Bool = true, on access: (any GitHubAccess)? = nil) -> BranchFlow {
        BranchFlow(
            sends: sends, github: GitHubClient(access: access ?? github), merger: merger,
            turns: turns, busy: { [unowned self] _ in busy },
            ended: { [polls] in polls.record(true) },
            eventLine: { [lines] in lines.record($0) }, log: log.writer,
            now: { [unowned self] in time })
    }

    init(_ branch: FakeBranch = FakeBranch()) throws {
        pr = try Rows.key("Owner-A/Repo-A#7")
        try show(branch)
    }

    func show(_ branch: FakeBranch) throws {
        github.answers[BranchQueries.nowName] = .success(try branch.answer())
    }

    // GitHub's answer to the write, with what the branch is after it.
    func answer(_ answer: Result<Data, GitHubError>, then branch: FakeBranch) throws {
        let after = try branch.answer()
        github.answers["updatePullRequestBranch"] = answer
        github.onWrite = { [github] _ in
            github.answers[BranchQueries.nowName] = .success(after)
        }
    }

    func click(on shown: FakeBranch = FakeBranch()) async throws -> UpdateResult? {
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
        let now = try FakeBranch(target: "topic-below").read()
        #expect(now.hold == nil && now.isRequired && now.approvers == ["reviewer-b"])
        #expect(now.target == "topic-below" && now.branch == "topic")
        let cases: [(String, Any, UpdateHold?)] = [
            ("mergeStateStatus", "BLOCKED", nil),
            ("state", "MERGED", .closed), ("viewerDidAuthor", false, .notYours),
            ("mergeable", "CONFLICTING", .conflicts("main")),
            ("mergeStateStatus", "DIRTY", .conflicts("main")),
            ("isMergeQueueEnabled", true, .queue("main")),
            ("stack", ["baseRefName": "main"], .stack),
            ("viewerCanUpdateBranch", false, .notAllowed), ("mergeable", "UNKNOWN", .checking),
        ]
        for (field, value, hold) in cases {
            let now = try FakeBranch(fields: [field: value]).read()
            expectEqual(now.hold, hold, "\(field)")
            #expect(!now.isRequired || field != "mergeStateStatus")
        }
        // It isn't behind as far as GitHub says, so a no can also mean that it's up to date.
        let no: [String: Any] = ["viewerCanUpdateBranch": false, "mergeStateStatus": "CLEAN"]
        try expectEqual(FakeBranch(fields: no).read().hold, .unavailable)
        for field in ["viewerCanUpdateBranch", "isMergeQueueEnabled", "stack", "approvals"] {
            let whole = try JSONDecoder().decode(JSONValue.self, from: FakeBranch().answer())
            var pull = try #require(
                whole.object?["data"]?.object?["repository"]?.object?["pullRequest"]?.object)
            pull[field] = nil
            let cut: JSONValue = ["data": ["repository": ["pullRequest": .object(pull)]]]
            expectEqual(BranchNow.decode(try JSONEncoder().encode(cut)), .failure(.badAnswer))
        }
    }

    // One click, one write with the commit on the screen, and the branch says it's there.
    @Test func oneClickUpdatesTheBranch() async throws {
        let f = try Fixture()
        try f.answer(took, then: FakeBranch().updated)
        try await expectEqual(f.click(), updated())
        let write = GitHubWrite.updateBranch(
            pr: try Rows.node("PR_1"), head: try Rows.commit("a"), click: UserClick())
        let read = FakeGitHub.Call.read(BranchQueries.nowName)
        expectEqual(f.github.calls, [read, .write(write), read])
        expectEqual(f.lines.values, ["Reviews: Updated Owner-A/Repo-A#7 with main."])
        #expect(f.polls.values.count == 1 && f.flow.running.isEmpty)
        await f.poll(60)
        expectEqual(f.github.calls.count, 3)
    }

    // What changed while the sheet was open stops it before the write: a push, another target,
    // conflicts, and an approval that the sheet didn't name.
    @Test func whatChangedWhileTheSheetWasOpenSendsNothing() async throws {
        let changed: [(FakeBranch, UpdateHold)] = [
            (FakeBranch().with("b", "a", by: "reviewer-b"), .pushed(by: "reviewer-b")),
            (FakeBranch(target: "develop"), .target("develop")),
            (FakeBranch(fields: ["mergeable": "CONFLICTING"]), .conflicts("main")),
            (FakeBranch(approvers: ["reviewer-b", "reviewer-d"]), .approved("reviewer-d")),
        ]
        for (branch, hold) in changed {
            let f = try Fixture(branch)
            try await expectEqual(f.click(), .held(hold))
            expectEqual(f.writes, 0)
        }
        let f = try Fixture()
        f.github.answers[BranchQueries.nowName] = .failure(.timedOut)
        try await expectEqual(f.click(), .failed(.timedOut))
        expectEqual(f.writes, 0)
        expectEqual(
            f.log.problems.map(\.text), ["Bifrost couldn't read Owner-A/Repo-A#7 on GitHub."])
    }

    // Nothing goes while Bifrost works on the PR, also when that starts during the read, and a
    // second click during the first does nothing.
    @Test func ownWorkAndASecondClickSendNothing() async throws {
        let f = try Fixture()
        f.busy = true
        try await expectEqual(f.click(), .held(.busy))
        #expect(f.github.calls.isEmpty)
        f.busy = false
        // A submission of your draft goes.
        await f.turns.take(f.pr)
        try await expectEqual(f.click(), .held(.busy))
        #expect(f.github.calls.isEmpty)
        f.turns.give(f.pr)
        f.github.onRead = { [unowned f] _ in f.busy = true }
        try await expectEqual(f.click(), .held(.busy))
        expectEqual(f.writes, 0)
        f.github.onRead = nil
        f.busy = false
        f.github.answers["updatePullRequestBranch"] = took
        let shown = try FakeBranch().read()
        f.github.onWrite = { [unowned f] _ in
            await f.flow.update(f.pr, shown, click: UserClick())
        }
        _ = try await f.click()
        expectEqual(f.writes, 1)
    }

    // A refusal says why in GitHub's words, such as for a workflow file, and nothing is looked for.
    // When the branch has moved on by then, somebody pushed in the moment before the write.
    @Test func aRefusalAndAPushInBetweenAreTwoThings() async throws {
        let f = try Fixture()
        let refused = GitHubError.refused("refusing to allow an OAuth App to update workflow")
        try f.answer(.failure(refused), then: FakeBranch())
        try await expectEqual(f.click(), .failed(refused))
        await f.poll(60)
        #expect(f.github.calls.count == 3 && f.flow.results[f.pr] == .failed(refused))
        let text = "GitHub didn't take the branch update of Owner-A/Repo-A#7."
        expectEqual(f.log.records.map(\.text), [text])

        try f.answer(.failure(refused), then: FakeBranch().with("b", "a", by: "reviewer-b"))
        try await expectEqual(f.click(), .pushedFirst(by: "reviewer-b"))
        #expect(f.lines.values.isEmpty && f.log.records.count == 1)
    }

    // An answer that got lost, or a yes that the branch doesn't show yet, is looked for and never
    // sent again. It ends when the branch has it, also below a later push, or when nothing has
    // come for half a minute. Anything else on the branch may have it or not, and nobody's told
    // that it wasn't updated.
    @Test func oneInDoubtIsLookedForAndNeverRepeated() async throws {
        let ends: [(FakeBranch, UpdateResult)] = [
            (FakeBranch().updated, try updated()),
            (FakeBranch().updated.with("f", "e", by: "reviewer-b"), try updated()),
            (FakeBranch().with("b", "a", by: "reviewer-b"), .cannotTell),
            (FakeBranch().with("e", "da", by: "viewer-a"), .cannotTell),
            (FakeBranch(target: "develop").updated, .cannotTell),
            // GitHub never lists the new commit.
            (FakeBranch(head: "b"), .cannotTell),
            // The merge of another branch, whose own commit is in the PR too.
            (
                FakeBranch().with("c", "0", by: "reviewer-b").with("f", "ac", by: "reviewer-b"),
                .cannotTell
            ),
        ]
        for answer in [took, .failure(.timedOut), .failure(.unknownOutcome(""))] {
            for (branch, end) in ends {
                let f = try Fixture()
                try f.answer(answer, then: FakeBranch())
                try await expectEqual(f.click(), .notConfirmed)
                await f.poll(10)
                expectEqual(f.flow.results[f.pr], .notConfirmed)
                // GitHub names the new commit and doesn't list it yet.
                try f.show(FakeBranch(head: branch.head))
                await f.poll(20)
                f.github.answers[BranchQueries.nowName] = .failure(.timedOut)
                await f.poll(70)
                expectEqual(f.flow.results[f.pr], .notConfirmed)
                try f.show(branch)
                await f.poll(80)
                #expect(f.flow.results[f.pr] == end && f.writes == 1)
            }
            let f = try Fixture()
            try f.answer(answer, then: FakeBranch())
            _ = try await f.click()
            await f.poll(30)
            #expect(f.flow.results[f.pr] == .notThere && f.writes == 1)
            let reads = f.github.calls.count
            await f.poll(90)
            expectEqual(f.github.calls.count, reads)
        }
    }

    // Two calls could make two merges, so a click while one is in doubt only looks. Once the branch
    // hasn't changed for half a minute, the next one sends again.
    @Test func aClickWhileOneIsInDoubtOnlyLooks() async throws {
        let f = try Fixture()
        try f.answer(.failure(.timedOut), then: FakeBranch())
        try await expectEqual(f.click(), .notConfirmed)
        f.time = Rows.now.addingTimeInterval(10)
        try await expectEqual(f.click(), .notConfirmed)
        f.time = Rows.now.addingTimeInterval(40)
        try await expectEqual(f.click(), .notThere)
        expectEqual(f.writes, 1)
        // One row for it, which doesn't say that it failed.
        let text = "Bifrost can't tell whether GitHub has the branch update of Owner-A/Repo-A#7."
        #expect(f.log.records.map(\.text) == [text] && f.log.problems.count == 1)
        try f.answer(took, then: FakeBranch().updated)
        try await expectEqual(f.click(), updated())
        #expect(f.writes == 2 && f.log.problems.isEmpty)
    }

    // GitHub took it, and the branch never shows it. That's a row once the wait is over.
    @Test func anUpdateThatNeverShowsIsARecord() async throws {
        let f = try Fixture()
        try f.answer(took, then: FakeBranch())
        #expect(try await f.click() == .notConfirmed && f.log.records.isEmpty)
        await f.poll(30)
        #expect(f.flow.results[f.pr] == .notThere && f.log.problems.count == 1)
    }

    // Another click after a lost answer finds that the first one worked, also after a restart, and
    // doesn't update twice.
    @Test(arguments: [false, true]) func aSecondClickFindsTheFirst(_ restart: Bool) async throws {
        var f = try Fixture()
        try f.answer(.failure(.timedOut), then: FakeBranch())
        try await expectEqual(f.click(), .notConfirmed)
        let first = f.writes
        if restart { f = try Fixture() }
        try f.show(FakeBranch().updated)
        try await expectEqual(f.click(), updated())
        #expect(f.writes == (restart ? 0 : first) && f.lines.values.count == (restart ? 0 : 1))
    }

    // The commits that come in are asked for from the PR's side, with the target's owner, as the
    // branch can be in a fork.
    @Test func theSheetListsWhatComesIn() async throws {
        let github = FakeGitHub()
        let asked = Recorder<GraphQLValue?>()
        let text =
            #"{"data":{"repository":{"pullRequest":{"headRef":{"compare":{"aheadBy":14,"#
            + #""commits":{"nodes":[{"oid":"\#(FakeBranch.hex("d"))","messageHeadline":"Fix it","#
            + #""author":{"name":"Reviewer B"}}]}}}}}}}"#
        github.onQuery = { query in
            asked.record(query.variables["target"])
            return .success(Data(text.utf8))
        }
        let incoming = try await BranchQueries.incoming(
            Rows.key("Owner-A/Repo-A#7"), from: "main", on: GitHubClient(access: github))
        #expect(incoming.count == 14 && incoming.commits.map(\.headline) == ["Fix it"])
        expectEqual(asked.values, [.string("Owner-A:main")])
    }

    // MARK: - With other things

    // Switched off, it doesn't even read.
    @Test func switchedOffNothingGoes() async throws {
        let f = try Fixture()
        let off = f.makeFlow(sends: false)
        await off.update(f.pr, try FakeBranch().read(), click: UserClick())
        #expect(off.results[f.pr] == .switchedOff && f.github.calls.isEmpty)
        #expect(!off.isBusy(f.pr))
    }

    // Bifrost Inside reads the branch, and the write stops at its filter even with the switch on.
    // Nothing's in doubt after that.
    @Test func bifrostInsideReadsAndNeverUpdates() async throws {
        let f = try Fixture()
        let answer = String(decoding: try FakeBranch().answer(), as: UTF8.self)
        let base = FakeRunner(ExecResult(.exited(0), stdout: answer))
        let folder = URL(filePath: "/nonexistent-bifrost-test/reviews")
        let inside = f.makeFlow(
            on: GHRunner(
                gh: GHCommand(
                    path: "gh", environment: [:], folder: folder,
                    runner: ReadOnlyRunner(base, in: folder, refused: { _, _ in }))))
        await inside.update(f.pr, try FakeBranch().read(), click: UserClick())
        #expect(inside.results[f.pr] == .failed(.readOnly) && !inside.isBusy(f.pr))
        // The read before it and the one after, which finds the branch as it was.
        expectEqual(base.commands.count, 2)
        for command in base.commands {
            let sent = String(decoding: try #require(command.input), as: UTF8.self)
            #expect(sent.contains("query BranchUpdate") && !sent.contains("mutation"))
        }
    }

    // GitHub's own answer for an update that brings in a workflow, when the sign-in may not change
    // those: an error beside an empty result. It's a no, so nothing is in doubt.
    @Test func anUpdateThatBringsInAWorkflowSaysWhyItWasRefused() async throws {
        let f = try Fixture()
        let why =
            "refusing to allow an OAuth App to create or update workflow "
            + "`.github/workflows/ci.yml` without `workflow` scope"
        let refusal =
            #"{"data":{"updatePullRequestBranch":null},"errors":[{"type":"FORBIDDEN","message":""#
            + why + #""}]}"#
        let answer = String(decoding: try FakeBranch().answer(), as: UTF8.self)
        let gh = FakeRunner { command in
            let text = String(decoding: command.input ?? Data(), as: UTF8.self)
            return text.contains("mutation")
                ? ExecResult(.exited(1), stdout: refusal, stderr: "gh: \(why)")
                : ExecResult(.exited(0), stdout: answer)
        }
        let flow = f.makeFlow(
            on: GHRunner(
                gh: GHCommand(
                    path: "gh", environment: [:],
                    folder: URL(filePath: "/nonexistent-bifrost-test/reviews"), runner: gh)))
        await flow.update(f.pr, try FakeBranch().read(), click: UserClick())
        #expect(flow.results[f.pr] == .failed(.refused(why)) && !flow.isInDoubt(f.pr))
        expectEqual(flow.results[f.pr]?.message.contains(why), true)
        let sent = gh.commands.count
        await flow.check()
        expectEqual(gh.commands.count, sent)
    }

    // An update and a merge of the same PR never go together, whichever was first, and neither goes
    // while the other may still land.
    @Test func anUpdateAndAMergeNeverGoTogether() async throws {
        let f = try Fixture()
        let offer = MergeOffer(
            head: try Rows.commit("a"), base: "main", method: .squash, methods: [.squash])
        @MainActor func merge() async -> MergeRefusal? {
            do throws(MergeRefusal) {
                try await f.merger.merge(f.pr, offer, method: .squash, click: UserClick())
                return nil
            } catch {
                return error
            }
        }
        _ = f.flow
        let during = Recorder<MergeRefusal?>()
        try f.answer(.failure(.timedOut), then: FakeBranch())
        let landed = f.github.onWrite
        f.github.onWrite = {
            await landed?($0)
            during.record(await merge())
        }
        try await expectEqual(f.click(), .notConfirmed)
        #expect(during.values == [.updating] && f.writes == 1)
        #expect(await merge() == .updating && f.flow.isInDoubt(f.pr))
        await f.poll(30)
        #expect(f.flow.results[f.pr] == .notThere && !f.flow.isBusy(f.pr))

        // Now a merge goes, whose answer gets lost.
        let head = FakeBranch.hex("a")
        let fresh =
            #"{"data":{"repository":{"squashMergeAllowed":true,"mergeCommitAllowed":true,"#
            + #""rebaseMergeAllowed":false,"pullRequest":{"id":"PR_1","state":"OPEN","#
            + #""isDraft":false,"headRefOid":"\#(head)","baseRefName":"main","#
            + #""mergeStateStatus":"CLEAN","isMergeQueueEnabled":false}}}}"#
        f.github.answers[MergeQueries.freshName] = .success(Data(fresh.utf8))
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        let update = Recorder<UpdateResult?>()
        let shown = try FakeBranch().read()
        f.github.onWrite = { [unowned f] _ in
            await f.flow.update(f.pr, shown, click: UserClick())
            update.record(f.flow.results[f.pr])
        }
        await expectEqual(merge(), .failed(.timedOut))
        expectEqual(update.values, [.held(.busy)])
        f.github.onWrite = nil
        #expect(f.merger.running.isEmpty && f.merger.isBusy(f.pr))
        try await expectEqual(f.click(), .held(.busy))
        expectEqual(f.writes, 2)
    }
}
