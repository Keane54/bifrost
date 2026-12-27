import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What GitHub said about the pull requests of the list, the ones you've been in and the one under
// the pointer (docs/behaviour/review-window.md, "What's read").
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
        // For one of them.
        var errors: [PRKey: GitHubError] = [:]
        var gates: [PRKey: TestSignal] = [:]
        // Every read that started, as "head 1" and "talk 1".
        var reads: [String] = []

        func answer(_ what: String, _ pr: PRKey) async throws {
            reads.append("\(what) \(pr.number)")
            if let gate = gates[pr] { _ = await gate.value(within: testWaitLimit) }
            if let error = error ?? errors[pr] { throw error }
        }

        // The numbers of what was read, in the order it was first asked for.
        var numbers: [Int] {
            var seen: [Int] = []
            for read in reads {
                guard let number = read.split(separator: " ").last.flatMap({ Int($0) }),
                    !seen.contains(number)
                else { continue }
                seen.append(number)
            }
            return seen
        }
    }

    private let world = World()
    private let clock = ManualClock()
    private let links = ReviewPageLinks()
    private let facts: PRFacts
    private let one: PRKey
    private let two: PRKey
    private let three: PRKey

    init() throws {
        (one, two, three) = (try Workspace.key(1), try Workspace.key(2), try Workspace.key(3))
        world.list.queue = try Workspace.queue(1...30)
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        links.list = { [world] in world.list }
        links.head = { [world] pr in
            try await world.answer("head", pr)
            return PRHead(read: HeadRead(author: "user-a", headRef: world.title, head: commit))
        }
        links.talk = { [world] pr in
            try await world.answer("talk", pr)
            return FullPR(key: pr, title: world.title, author: "user-a", headSHA: commit)
        }
        facts = Self.facts(links, world, clock)
    }

    private static func facts(
        _ links: ReviewPageLinks, _ world: World, _ clock: ManualClock
    ) -> PRFacts {
        let facts = PRFacts(links: links, clock: clock, now: { [world] in world.time })
        facts.order = { [world] in world.list.queue.rows }
        return facts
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
        world.list.queue = try Workspace.queue(2...102)
        for number in 3...102 { await open(try Workspace.key(number)) }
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

    // MARK: - The list

    private func list(_ numbers: ClosedRange<Int>, changed: Set<Int> = []) throws {
        world.list.queue = PRQueue(
            try numbers.map { number in
                var row = try Workspace.row(number)
                let isChanged = changed.contains(number)
                row.stamp = .init(updatedAt: isChanged ? world.time : Workspace.now)
                return row
            })
    }

    private func areKept(_ numbers: ClosedRange<Int>) async throws {
        let keys = try numbers.map(Workspace.key)
        await waitUntil { keys.allSatisfy(facts.isKept) }
    }

    // It waits for the one that's open, and never has more than two on the way.
    @Test func theListIsReadInItsOrder() async throws {
        try list(1...5)
        let keys = try (1...5).map(Workspace.key)
        for pr in keys { world.gates[pr] = TestSignal() }
        facts.open(one)
        facts.start()
        await waitUntil { world.reads.count == 2 }
        expectEqual(world.numbers, [1])
        world.gates[one]?.send()
        await waitUntil { world.reads.count == 6 }
        expectEqual(world.numbers, [1, 2, 3])
        world.gates[three]?.send()
        await waitUntil { world.reads.count == 8 }
        expectEqual(world.numbers, [1, 2, 3, 4])
        for pr in keys { world.gates[pr]?.send() }
        try await areKept(1...5)
        expectEqual(world.reads.count, 10)
        #expect(facts.pr == one && shown == ["one", "one"])
        // It's there at once, and read again behind that once it isn't new any more.
        world.time += 61
        facts.open(two)
        #expect(shown == ["one", "one"] && facts.headRead != nil && facts.talkRead != nil)
        await settled()
    }

    @Test func onlyWhatChangedIsReadAtTheNextLook() async throws {
        try list(1...5)
        await open(one)
        facts.start()
        try await areKept(1...5)
        world.reads = []
        world.time += 120
        await poll()
        // The one that's open is read at every look.
        expectEqual(world.reads.sorted(), ["head 1", "talk 1"])
        world.reads = []
        try list(1...6, changed: [3, 5])
        world.title = "new"
        await poll()
        try await areKept(1...6)
        await waitUntil { world.reads.count == 8 }
        expectEqual(world.numbers, [1, 3, 5, 6])
        facts.open(three)
        expectEqual(shown, ["new", "new"])
        await settled()
        // It also goes on with nothing open.
        let closed = Self.facts(links, world, clock)
        world.reads = []
        try list(1...7)
        closed.follow()
        #expect(world.reads.isEmpty)
        closed.start()
        let seven = try Workspace.key(7)
        await waitUntil { closed.isKept(seven) }
        closed.stop()
    }

    @Test func theRowUnderThePointerGoesBeforeTheList() async throws {
        try list(1...9)
        let keys = try (1...9).map(Workspace.key)
        for pr in keys.dropFirst() { world.gates[pr] = TestSignal() }
        await open(one)
        facts.start()
        await waitUntil { world.reads.count == 6 }
        await rest(on: keys[8])
        world.gates[two]?.send()
        await waitUntil { world.reads.count == 8 }
        expectEqual(world.numbers, [1, 2, 3, 9])
        facts.stop()
        for pr in keys { world.gates[pr]?.send() }
    }

    // GitHub's limits and a network that's gone are in the way of all of them. The one that met it
    // goes last at the next look, or a pull request GitHub always takes too long for would keep the
    // others from their turn.
    @Test(arguments: [
        GitHubError.refused("API rate limit exceeded for user ID 1."), .timedOut,
        .unknownOutcome("error connecting to api.github.com"), .notLoggedIn,
    ])
    func aLimitStopsItUntilTheNextLook(_ error: GitHubError) async throws {
        try list(1...6)
        await open(one)
        world.gates[three] = TestSignal()
        world.errors[two] = error
        facts.start()
        await waitUntil { world.reads.count == 6 }
        // The failure is in, and the third is still on its way.
        await waitUntil { facts.isHeldUp }
        world.gates[three]?.send()
        try await areKept(3...3)
        expectEqual(world.numbers, [1, 2, 3])
        world.reads = []
        await poll()
        try await areKept(3...6)
        await waitUntil { world.numbers.contains(2) }
        expectEqual(world.numbers, [1, 4, 5, 6, 2])
    }

    // What's wrong with one of them says nothing about the others.
    @Test func oneThatIsRefusedIsPassedOver() async throws {
        try list(1...5)
        await open(one)
        world.errors[two] = .refused("HTTP 404: Not Found")
        world.errors[three] = .badAnswer
        facts.start()
        try await areKept(4...5)
        #expect(!facts.isHeldUp && !facts.isKept(two))
        // Once at each look.
        expectEqual(world.reads.count, 10)
    }

    @Test func closingTheWindowStopsItAndKeepsWhatsThere() async throws {
        try list(1...6)
        let keys = try (1...6).map(Workspace.key)
        await open(one)
        world.gates[keys[3]] = TestSignal()
        world.gates[keys[4]] = TestSignal()
        facts.start()
        await waitUntil { world.reads.count == 10 }
        facts.stop()
        world.gates[keys[3]]?.send()
        world.gates[keys[4]]?.send()
        world.gates = [:]
        world.reads = []
        // The window that opens next has a page of its own.
        let next = Self.facts(links, world, clock)
        next.open(two)
        #expect(next.head?.value != nil && next.talk?.value != nil && !next.isReading)
        next.start()
        await waitUntil { keys.dropFirst(3).allSatisfy(next.isKept) }
        expectEqual(world.numbers, [4, 5, 6])
        next.stop()
        // Unless somebody else has signed in meanwhile.
        world.list.account = "user-b"
        let theirs = Self.facts(links, world, clock)
        theirs.open(two)
        #expect(theirs.head == nil && !theirs.isKept(one))
        theirs.stop()
    }

    // More than there's room for: the first hundred stay, and none is read over and over because
    // another took its place.
    @Test func aLongListIsReadAsFarAsThereIsRoom() async throws {
        try list(1...120)
        await open(one)
        facts.start()
        try await areKept(1...100)
        world.reads = []
        await poll()
        expectEqual(world.reads.sorted(), ["head 1", "talk 1"])
        #expect(facts.isKept(two))
    }
}
