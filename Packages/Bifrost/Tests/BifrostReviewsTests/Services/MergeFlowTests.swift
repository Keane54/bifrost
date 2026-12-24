// The Merge button's write (docs/behaviour/reviews.md, "Merging") on FakeGitHub: the fresh read
// of the PR before the one merge of the head the row showed, the poll after it, GitHub's refusal
// in the app's plain error text, Bifrost's own work that keeps it back, the hold until a later
// poll and the Event log line. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The polls of the tests, and whether Bifrost works on the PR now. A test moves them.
@MainActor
private final class World {
    var polls = PollCount()
    var busy = false
}

@MainActor
private struct Fixture {
    let github = FakeGitHub()
    let world = World()
    let asked = Recorder<Int>()
    let lines = Recorder<String>()
    let log = TestLog()
    let turns = PRTurns()
    let flow: MergeFlow
    let pr: PRKey
    let offer: MergeOffer

    init() throws {
        let (world, asked, lines) = (world, asked, lines)
        flow = MergeFlow(
            github: GitHubClient(access: github), polls: { world.polls },
            busy: { _ in world.busy }, ended: { asked.record(asked.values.count) },
            eventLine: { lines.record($0) }, log: log.writer, turns: turns)
        pr = try Rows.key("Owner-A/Repo-A#7")
        offer = MergeOffer(
            head: try Rows.commit("a"), base: "main", method: .squash, methods: [.merge, .squash])
        answerFresh()
    }

    // GitHub's answer to the fresh read: the PR open and ready on the head and base of the offer,
    // with the merge status.
    func answerFresh(status: String = "CLEAN", state: String = "OPEN") {
        let head = String(repeating: "a", count: 40)
        let text = #"{"data":{"repository":{"squashMergeAllowed":true,"mergeCommitAllowed":true,"#
            + #""rebaseMergeAllowed":false,"pullRequest":{"id":"PR_1","state":"\#(state)","#
            + #""isDraft":false,"headRefOid":"\#(head)","baseRefName":"main","#
            + #""mergeStateStatus":"\#(status)"}}}}"#
        github.answers[MergeQueries.freshName] = .success(Data(text.utf8))
    }

    // GitHub's answer to a merge, merged or not.
    func answer(merged: Bool) {
        let text = #"{"data":{"mergePullRequest":{"pullRequest":{"id":"PR_1","merged":"#
            + "\(merged)}}}}"
        github.answers["mergePullRequest"] = .success(Data(text.utf8))
    }

    func merge(_ method: MergeMethod) async -> MergeRefusal? {
        do throws(MergeRefusal) {
            try await flow.merge(pr, offer, method: method, click: UserClick())
            return nil
        } catch {
            return error
        }
    }

    // A poll starts after the merge and answers.
    func poll() {
        world.polls.started += 1
        world.polls.answered = world.polls.started
    }
}

@MainActor
@Suite("the Merge button's write", .testTimeLimit)
struct MergeFlowTests {
    // A confirmed merge reads the PR from GitHub first, then sends one write with the chosen
    // method, the ID GitHub gave and the head the row showed. The Event log gets a line, and the
    // next poll takes the row away.
    @Test func aMergeReadsThePRThenSendsOneWriteThatExpectsTheHead() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        #expect(await f.merge(.merge) == nil)
        let write = GitHubWrite.mergePR(
            pr: try Rows.node("PR_1"), head: try Rows.commit("a"), method: .merge,
            click: UserClick())
        #expect(f.github.calls == [.read(MergeQueries.freshName), .write(write)])
        #expect(f.asked.values.count == 1)
        #expect(f.lines.values == ["Reviews: Merged Owner-A/Repo-A#7 into main."])
    }

    // A submission of your draft is still writing to the PR, so the merge sends nothing.
    @Test func aMergeDoesNotGoDuringASubmission() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        await f.turns.take(f.pr)
        #expect(await f.merge(.squash) == .notReady && f.github.calls.isEmpty)
        f.turns.give(f.pr)
        #expect(await f.merge(.squash) == nil && !f.turns.isTaken(f.pr))
    }

    // A fresh read that no longer shows the PR as the dialog named it, such as one a reviewer
    // blocked since the last poll, sends nothing, and so does a read that fails, which gives its
    // reason.
    @Test func aPRThatChangedSinceThePollIsNotMerged() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        // UNSTABLE is a PR with a check that failed or still runs, though no rule asks for it.
        for status in ["BLOCKED", "BEHIND", "UNSTABLE"] {
            f.answerFresh(status: status)
            #expect(await f.merge(.squash) == .notReady, "\(status)")
        }
        f.github.answers[MergeQueries.freshName] = .failure(.refused("Not Found"))
        #expect(await f.merge(.squash) == .failed(.refused("Not Found")))
        #expect(f.github.calls == Array(repeating: .read(MergeQueries.freshName), count: 4))
        #expect(f.asked.values.isEmpty && f.lines.values.isEmpty)
        // Only the read is a failure, and the next one that gets through ends it.
        #expect(f.log.problems.map(\.text) == ["Bifrost couldn't read Owner-A/Repo-A#7 on GitHub."])
        f.answerFresh(status: "BLOCKED")
        #expect(await f.merge(.squash) == .notReady && f.log.problems.isEmpty)
    }

    // GitHub's refusal comes back with GitHub's own reason, in the app's plain error text, and a
    // poll follows so the row shows what GitHub says now. A refusal holds nothing, so the next
    // click can go.
    @Test func aRefusedMergeSaysWhy() async throws {
        let f = try Fixture()
        let moved = "Head branch was modified. Review and try the merge again."
        f.github.answers["mergePullRequest"] = .failure(.refused(moved))
        let refusal = await f.merge(.squash)
        #expect(refusal == .failed(.refused(moved)))
        #expect(refusal?.message == "GitHub refused the request: \(moved)")
        #expect(f.asked.values.count == 1 && !f.flow.waitsForPoll(f.pr))
        #expect(f.lines.values.isEmpty)
        #expect(
            f.log.problems.map(\.text) == ["GitHub didn't take the merge of Owner-A/Repo-A#7."])
        #expect(f.log.problems.map(\.detail) == [moved])
        // An answer that doesn't say the PR merged can't be read as a merge.
        f.answer(merged: false)
        #expect(await f.merge(.squash) == .failed(.badAnswer))
        #expect(f.asked.values.count == 2 && f.lines.values.isEmpty)
        #expect(f.log.problems.last?.text == unclear)
        f.poll()
        f.answer(merged: true)
        #expect(await f.merge(.squash) == nil && f.log.problems.isEmpty)
    }

    private let unclear =
        "Bifrost can't tell whether GitHub has the merge of Owner-A/Repo-A#7."

    // A merge whose answer got lost never counts as failed. The first good poll after it looks once
    // whether it did merge, and sends nothing.
    @Test(arguments: [true, false]) func aMergeInDoubtIsLookedUpOnce(merges: Bool) async throws {
        let f = try Fixture()
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        #expect(await f.merge(.squash) == .failed(.timedOut))
        #expect(f.log.records.map(\.text) == [unclear])
        await f.flow.check()
        #expect(f.github.calls.count == 2)
        f.poll()
        f.answerFresh(state: merges ? "MERGED" : "OPEN")
        await f.flow.check()
        await f.flow.check()
        #expect(f.github.calls.count == 3)
        #expect(f.log.records.count == 1 && f.log.problems.isEmpty == merges)
        #expect(f.lines.values.count == (merges ? 1 : 0))
    }

    // A method the repository doesn't allow sends nothing, and neither does a merge while Bifrost
    // works on the PR, also when that work starts during the fresh read.
    @Test func ownWorkAndAMethodTheRepositoryDoesNotAllowSendNothing() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        #expect(await f.merge(.rebase) == .notReady)
        f.world.busy = true
        #expect(await f.merge(.squash) == .notReady)
        #expect(f.github.calls.isEmpty)
        f.world.busy = false
        let world = f.world
        f.github.onRead = { _ in world.busy = true }
        #expect(await f.merge(.squash) == .notReady)
        #expect(f.github.calls == [.read(MergeQueries.freshName)])
        #expect(f.asked.values.isEmpty)
    }

    // While a merge of the PR runs, a second one sends nothing. After a merge that GitHub took, or
    // may have taken, the PR waits for a poll that started after it, so a second confirm can't
    // send a second merge. A poll that was already running doesn't end the wait.
    @Test func oneMergeOfAPRUntilAPollShowsIt() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        let second = Recorder<MergeRefusal?>()
        f.github.onWrite = { _ in second.record(await f.merge(.squash)) }
        f.world.polls = PollCount(started: 3, answered: 2)
        #expect(await f.merge(.squash) == nil)
        #expect(second.values == [.notReady])
        f.github.onWrite = nil
        #expect(f.flow.waitsForPoll(f.pr))
        #expect(await f.merge(.squash) == .notReady)
        f.world.polls.answered = 3
        #expect(f.flow.waitsForPoll(f.pr))
        f.poll()
        #expect(!f.flow.waitsForPoll(f.pr))
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        #expect(await f.merge(.squash) == .failed(.timedOut))
        #expect(f.flow.waitsForPoll(f.pr))
        let writes = f.github.calls.filter { if case .write = $0 { true } else { false } }
        #expect(writes.count == 2)
    }
}
