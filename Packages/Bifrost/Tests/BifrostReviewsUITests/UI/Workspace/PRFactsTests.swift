import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What GitHub said about the pull requests you've been in, and about the one under the pointer
// (docs/behaviour/review-window.md, "What's read").
@Suite("what's kept of a pull request", .testTimeLimit)
@MainActor
struct PRFactsTests {
    // What GitHub and the list say, and what was asked.
    @MainActor
    private final class World {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now, account: "User-A")
        var time = Workspace.now
        var title = "one"
        var error: GitHubError?
        var gates: [PRKey: TestSignal] = [:]
        // Every read that started, as "head 1" and "talk 1".
        var reads: [String] = []

        func answer(_ what: String, _ pr: PRKey) async throws {
            reads.append("\(what) \(pr.number)")
            if let gate = gates[pr] { _ = await gate.value(within: testWaitLimit) }
            if let error { throw error }
        }
    }

    private let world = World()
    private let clock = ManualClock()
    private let facts: PRFacts
    private let one: PRKey
    private let two: PRKey
    private let three: PRKey

    init() throws {
        (one, two, three) = (try Workspace.key(1), try Workspace.key(2), try Workspace.key(3))
        world.list.queue = try Workspace.queue(1...30)
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let links = ReviewPageLinks()
        links.list = { [world] in world.list }
        links.head = { [world] pr in
            try await world.answer("head", pr)
            return PRHead(read: HeadRead(author: "user-a", headRef: world.title, head: commit))
        }
        links.talk = { [world] pr in
            try await world.answer("talk", pr)
            return FullPR(key: pr, title: world.title, author: "user-a", headSHA: commit)
        }
        facts = PRFacts(links: links, clock: clock, now: { [world] in world.time })
    }

    private func open(_ pr: PRKey) async {
        facts.open(pr)
        await settled()
    }

    private func settled() async {
        _ = try? await facts.headRead?.value
        await facts.talkRead?.value
    }

    private var shown: [String?] {
        [facts.head?.value?.read.headRef, facts.talk?.value?.title]
    }

    // The next look at GitHub.
    private func poll() async {
        world.list.lastPoll = world.list.lastPoll?.addingTimeInterval(60)
        facts.follow()
        await settled()
    }

    // MARK: - Going back

    @Test func aKeptReadIsThereAtOnceAndTheNewOneTakesItsPlace() async {
        await open(one)
        await open(two)
        await poll()
        world.title = "new"
        facts.open(one)
        expectEqual(shown, ["one", "one"])
        // It's up, but nothing that needs GitHub's last word goes by it.
        #expect(!facts.isHeadNew && !facts.isTalkNew)
        await settled()
        #expect(shown == ["new", "new"] && facts.isHeadNew && facts.isTalkNew)
    }

    @Test func withinAMinuteOfTheSameLookNothingIsReadAgain() async {
        await open(one)
        await open(two)
        world.reads = []
        world.time += 59
        await open(one)
        #expect(world.reads.isEmpty && shown == ["one", "one"] && facts.isTalkNew)
        world.time += 1
        await open(two)
        expectEqual(world.reads.sorted(), ["head 2", "talk 2"])
        // While Bifrost looks at GitHub again, as it does after a write, nothing's new.
        world.reads = []
        world.list.isRefreshing = true
        await open(one)
        expectEqual(world.reads.sorted(), ["head 1", "talk 1"])
    }

    @Test func aFailedReadKeepsTheOldOne() async {
        await open(one)
        await open(two)
        await poll()
        world.error = .timedOut
        await open(one)
        #expect(shown == ["one", "one"] && facts.isHeadOld && facts.isTalkOld)
        #expect(!facts.isHeadNew && !facts.isTalkNew)
        #expect(await !facts.freshTalk())
        // It isn't taken for a new one the next time either.
        world.error = nil
        await open(two)
        world.reads = []
        await open(one)
        #expect(world.reads.sorted() == ["head 1", "talk 1"] && !facts.isHeadOld)
    }

    // A comment of yours changed, and you went on before the conversations came again.
    @Test func whatYouChangedIsReadAgain() async {
        await open(one)
        world.gates[one] = TestSignal()
        let fresh = Task { await facts.freshTalk() }
        await waitUntil { world.reads.count == 3 }
        facts.open(two)
        world.gates[one]?.send()
        world.gates = [:]
        #expect(await !fresh.value)
        world.reads = []
        await open(one)
        expectEqual(world.reads, ["talk 1"])
        #expect(await facts.freshTalk())
    }

    @Test func anotherAccountDropsEverything() async {
        await open(one)
        await open(two)
        world.list.account = "user-a"
        facts.follow()
        #expect(facts.head != nil && facts.headRead == nil)
        world.list.account = "user-b"
        facts.follow()
        #expect(facts.head == nil && facts.talk == nil)
        await settled()
        facts.open(one)
        #expect(facts.head == nil && facts.talk == nil)
    }

    @Test func oneThatLeftTheListGoesAndSoDoesTheOldest() async throws {
        await open(one)
        await open(two)
        world.list.queue = try Workspace.queue(2...30)
        await poll()
        facts.open(one)
        #expect(facts.head == nil)
        for number in 3...22 { await open(try Workspace.key(number)) }
        facts.open(two)
        #expect(facts.head == nil)
        await settled()
        facts.open(try Workspace.key(10))
        #expect(facts.head != nil)
    }

    // MARK: - Reading ahead

    private func rest(on pr: PRKey) async {
        facts.point(at: pr)
        await clock.waitForSleepers(1)
        let timer = facts.resting.task
        clock.advance(by: PRFacts.rest)
        await timer?.value
    }

    @Test func aRowIsReadOnceThePointerHasRestedOnIt() async {
        await open(one)
        world.reads = []
        facts.point(at: two)
        await clock.waitForSleepers(1)
        clock.advance(by: PRFacts.rest / 2)
        facts.point(at: nil)
        #expect(world.reads.isEmpty)
        world.gates[two] = TestSignal()
        await rest(on: two)
        await waitUntil { world.reads.count == 2 }
        #expect(world.reads.sorted() == ["head 2", "talk 2"] && shown == ["one", "one"])
        // Opening it joins those.
        facts.open(two)
        #expect(facts.head == nil && facts.headRead != nil && facts.talkRead != nil)
        world.gates[two]?.send()
        await settled()
        #expect(world.reads.count == 2 && shown == ["one", "one"] && facts.isHeadNew)
    }

    // The third has its turn once one of the two is done, if the pointer is still there.
    @Test func onlyTwoAreReadAtATime() async throws {
        let four = try Workspace.key(4)
        await open(one)
        world.reads = []
        for pr in [two, three, four] { world.gates[pr] = TestSignal() }
        for pr in [two, three, four] { await rest(on: pr) }
        await waitUntil { world.reads.count == 4 }
        expectEqual(Set(world.reads), ["head 2", "talk 2", "head 3", "talk 3"])
        world.gates[two]?.send()
        await waitUntil { world.reads.count == 6 }
        expectEqual(world.reads.suffix(2).sorted(), ["head 4", "talk 4"])

        // One the pointer has left before its turn is never read.
        let five = try Workspace.key(5)
        await rest(on: five)
        facts.point(at: nil)
        world.gates[three]?.send()
        world.gates[four]?.send()
        await waitUntil { world.reads.count >= 6 }
        for pr in [three, four] {
            facts.open(pr)
            await settled()
        }
        expectEqual(world.reads.count, 6)
    }

    @Test func aRowThatIsNewEnoughIsNotReadAhead() async {
        await open(two)
        await open(one)
        world.reads = []
        await rest(on: two)
        #expect(world.reads.isEmpty)
    }
}
