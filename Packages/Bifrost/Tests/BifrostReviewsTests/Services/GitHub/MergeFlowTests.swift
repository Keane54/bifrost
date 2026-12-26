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
    var now = Rows.now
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
            eventLine: { lines.record($0) }, log: log.writer, turns: turns, now: { world.now })
        pr = try Rows.key("Owner-A/Repo-A#7")
        offer = MergeOffer(
            head: try Rows.commit("a"), base: "main", method: .squash, methods: [.merge, .squash])
        answerFresh()
    }

    // GitHub's answer to the fresh read: the PR open and ready on the head and base of the offer,
    // with the merge status.
    func answerFresh(
        status: String = "CLEAN", state: String = "OPEN", base: String = "main",
        queue: String? = "false"
    ) {
        let hasQueue = queue.map { #","isMergeQueueEnabled":\#($0)"# } ?? ""
        let head = String(repeating: "a", count: 40)
        let text = #"{"data":{"repository":{"squashMergeAllowed":true,"mergeCommitAllowed":true,"#
            + #""rebaseMergeAllowed":false,"pullRequest":{"id":"PR_1","state":"\#(state)","#
            + #""isDraft":false,"headRefOid":"\#(head)","baseRefName":"\#(base)","#
            + #""mergeStateStatus":"\#(status)"\#(hasQueue)}}}}"#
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
        expectEqual(f.github.calls, [.read(MergeQueries.freshName), .write(write)])
        expectEqual(f.asked.values.count, 1)
        expectEqual(f.lines.values, ["Reviews: Merged Owner-A/Repo-A#7 into main."])
    }

    // What the user made of the commit goes with it. A rebase makes none, so it takes nothing.
    @Test(arguments: [MergeMethod.squash, .rebase])
    func aMergeTakesTheWordsOfTheUser(method: MergeMethod) async throws {
        let f = try Fixture()
        f.answer(merged: true)
        f.github.answers[MergeQueries.freshName] = .success(
            try FakeMerge(repository: ["rebaseMergeAllowed": true]).answer())
        var offer = f.offer
        offer.methods = [.squash, .rebase]
        let message = MergeMessage(title: "Mine", body: "")
        try await f.flow.merge(
            f.pr, offer, method: method, message: message, click: UserClick())
        let write = GitHubWrite.mergePR(
            pr: try Rows.node("PR_1"), head: try Rows.commit("a"), method: method,
            message: method == .rebase ? MergeMessage() : message, click: UserClick())
        expectEqual(f.github.calls.last, .write(write))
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
            await expectEqual(f.merge(.squash), .notReady, "\(status)")
            // The sheet can be closed by then, so it's kept, and the Event log has a line.
            expectEqual(f.flow.results[f.pr], .refused(.notReady, head: f.offer.head))
        }
        expectEqual(
            Set(f.lines.values),
            [
                "Reviews: Didn't merge Owner-A/Repo-A#7. This pull request is no longer ready to "
                    + "merge."
            ])
        f.github.answers[MergeQueries.freshName] = .failure(.refused("Not Found"))
        await expectEqual(f.merge(.squash), .failed(.refused("Not Found")))
        expectEqual(f.github.calls, Array(repeating: .read(MergeQueries.freshName), count: 4))
        #expect(f.asked.values.isEmpty && f.lines.values.count == 3)
        // Only the read is a failure, and the next one that gets through ends it.
        expectEqual(
            f.log.problems.map(\.text), ["Bifrost couldn't read Owner-A/Repo-A#7 on GitHub."])
        f.answerFresh(status: "BLOCKED")
        #expect(await f.merge(.squash) == .notReady && f.log.problems.isEmpty)
    }

    // A merge into a branch with a queue would only join that, so it's done on GitHub. The same
    // when GitHub doesn't say whether there's one. Nothing is sent, and nothing is wrong.
    @Test(arguments: ["true", "null", nil])
    func aMergeQueueSendsNothing(queue: String?) async throws {
        let f = try Fixture()
        f.answer(merged: true)
        f.answerFresh(queue: queue)
        let refusal = await f.merge(.squash)
        expectEqual(refusal, queue == "true" ? .queue("main") : .queueUnknown)
        #expect(refusal?.isForGitHub == true)
        expectEqual(f.github.calls, [.read(MergeQueries.freshName)])
        #expect(f.log.problems.isEmpty)
    }

    // GitHub's refusal comes back with GitHub's own reason, in the app's plain error text, and a
    // poll follows so the row shows what GitHub says now. A refusal holds nothing, so the next
    // click can go.
    @Test func aRefusedMergeSaysWhy() async throws {
        let f = try Fixture()
        let moved = "Head branch was modified. Review and try the merge again."
        f.github.answers["mergePullRequest"] = .failure(.refused(moved))
        let refusal = await f.merge(.squash)
        expectEqual(refusal, .failed(.refused(moved)))
        expectEqual(refusal?.message, "GitHub refused the request: \(moved)")
        #expect(f.asked.values.count == 1 && !f.flow.waitsForPoll(f.pr))
        #expect(f.lines.values.isEmpty)
        expectEqual(
            f.log.problems.map(\.text), ["GitHub didn't take the merge of Owner-A/Repo-A#7."])
        expectEqual(f.log.problems.map(\.detail), [moved])
        // An answer that doesn't say the PR merged can't be read as a merge.
        f.answer(merged: false)
        await expectEqual(f.merge(.squash), .failed(.badAnswer))
        #expect(f.asked.values.count == 2 && f.lines.values.isEmpty)
        expectEqual(f.log.problems.last?.text, unclear)
        f.poll()
        f.answer(merged: true)
        #expect(await f.merge(.squash) == nil && f.log.problems.isEmpty)
    }

    private let unclear =
        "Bifrost can't tell whether GitHub has the merge of Owner-A/Repo-A#7."

    // A merge whose answer got lost never counts as failed. Each good poll after it looks whether
    // it did merge, and sends nothing. GitHub can take a moment, so one that isn't there only
    // counts as that once half a minute has passed.
    @Test(arguments: [true, false]) func aMergeInDoubtIsLookedFor(merges: Bool) async throws {
        let f = try Fixture()
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        await expectEqual(f.merge(.squash), .failed(.timedOut))
        expectEqual(f.log.records.map(\.text), [unclear])
        await f.flow.check()
        expectEqual(f.github.calls.count, 2)
        f.poll()
        // Until somebody knows, closing the sheet doesn't change that.
        f.flow.clear(f.pr)
        f.world.now.addTimeInterval(29)
        await f.flow.check()
        expectEqual(f.flow.results[f.pr], .notConfirmed)
        f.answerFresh(state: merges ? "MERGED" : "OPEN")
        f.world.now.addTimeInterval(1)
        await f.flow.check()
        await f.flow.check()
        expectEqual(f.github.calls.count, 4)
        expectEqual(f.flow.results[f.pr], merges ? .merged(base: "main") : .notThere)
        f.flow.clear(f.pr)
        expectEqual(f.flow.results[f.pr], merges ? .merged(base: "main") : nil)
        #expect(f.log.records.count == 1 && f.log.problems.isEmpty == merges)
        expectEqual(f.lines.values.count, (merges ? 1 : 0))
    }

    // While nobody knew, somebody else can have pointed it at another branch and merged it. What
    // counts is where GitHub says it went, and nothing says that Bifrost did it.
    @Test func aMergeFoundLaterSaysWhereItReallyWent() async throws {
        let f = try Fixture()
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        await expectEqual(f.merge(.squash), .failed(.timedOut))
        f.poll()
        f.answerFresh(state: "MERGED", base: "release/3")
        await f.flow.check()
        expectEqual(f.flow.results[f.pr], .merged(base: "release/3"))
        expectEqual(f.lines.values, ["Reviews: Owner-A/Repo-A#7 is merged into release/3."])
        #expect(f.log.problems.isEmpty)
    }

    // A method the repository doesn't allow sends nothing, and neither does a merge while Bifrost
    // works on the PR, also when that work starts during the fresh read.
    @Test func ownWorkAndAMethodTheRepositoryDoesNotAllowSendNothing() async throws {
        let f = try Fixture()
        f.answer(merged: true)
        await expectEqual(f.merge(.rebase), .notReady)
        f.world.busy = true
        await expectEqual(f.merge(.squash), .notReady)
        #expect(f.github.calls.isEmpty)
        f.world.busy = false
        let world = f.world
        f.github.onRead = { _ in world.busy = true }
        await expectEqual(f.merge(.squash), .notReady)
        expectEqual(f.github.calls, [.read(MergeQueries.freshName)])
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
        expectEqual(second.values, [.notReady])
        f.github.onWrite = nil
        #expect(f.flow.waitsForPoll(f.pr))
        await expectEqual(f.merge(.squash), .notReady)
        f.world.polls.answered = 3
        #expect(f.flow.waitsForPoll(f.pr))
        f.poll()
        #expect(!f.flow.waitsForPoll(f.pr))
        f.github.answers["mergePullRequest"] = .failure(.timedOut)
        await expectEqual(f.merge(.squash), .failed(.timedOut))
        #expect(f.flow.waitsForPoll(f.pr))
        let writes = f.github.calls.filter { if case .write = $0 { true } else { false } }
        expectEqual(writes.count, 2)
    }
}
