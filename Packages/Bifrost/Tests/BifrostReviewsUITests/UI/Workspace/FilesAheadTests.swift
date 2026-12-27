import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The files of the pull requests in the list, before you open any (docs/behaviour/
// review-window.md, "What's read").
@Suite("files ahead of you", .testTimeLimit)
@MainActor
struct FilesAheadTests {
    private let workspace: Workspace
    private let page: ReviewPage
    private var ahead: FilesAhead { page.files.ahead }
    // The numbers of what was compared, and of the repositories that were copied, in their order.
    private let compared = Recorder<Int>()
    private let copied = Recorder<String>()
    // One that's here has to be let through first.
    @MainActor
    private final class Gates {
        var now: [Int: TestSignal] = [:]
        var errors: [Int: any Error] = [:]
        var isHere: (PRKey) -> Bool = { _ in true }
    }
    private let gates = Gates()

    init() throws {
        workspace = try Workspace()
        page = workspace.page
        let (now, compare) = (workspace.links.now, workspace.links.compare)
        workspace.links.now = { [gates] pr, head in
            if let gate = gates.now[pr.number] { _ = await gate.value(within: testWaitLimit) }
            if let error = gates.errors[pr.number] { throw error }
            return try await now(pr, head)
        }
        workspace.links.compare = { [compared] in
            compared.record($0.key.number)
            return try await compare($0, $1)
        }
        workspace.links.hasCopy = { [gates] in gates.isHere($0) }
    }

    private func key(_ number: Int) throws -> PRKey { try Workspace.key(number) }

    private func list(
        _ numbers: [Int], changed: Set<Int> = [], change: (inout PRQueueRow) -> Void = { _ in }
    ) throws {
        workspace.source.list.queue = PRQueue(
            try numbers.map { number in
                var row = try Workspace.row(number)
                if changed.contains(number) { row.stamp = .init(updatedAt: Workspace.now) }
                change(&row)
                return row
            })
    }

    private func isMade(_ number: Int) throws -> Bool {
        workspace.links.kept.compared(workspace.links.question(try key(number))) != nil
    }

    private func areMade(_ numbers: Int...) async throws {
        await waitUntil { numbers.allSatisfy { (try? isMade($0)) == true } }
    }

    // Everything it can do now has been done.
    private func isDone() async {
        await waitUntil { page.facts.isIdle && ahead.running == nil }
    }

    // MARK: - The list

    @Test func theListIsComparedInItsOrderAndOpensAtOnce() async throws {
        gates.now[3] = TestSignal()
        page.open(try key(1))
        page.start()
        defer { page.stop() }
        try await areMade(2)
        // One at a time.
        await waitUntil { page.facts.isIdle }
        expectEqual(compared.values, [2])
        gates.now[3]?.send()
        try await areMade(2, 3, 4, 5)
        await isDone()
        // The one that's open is read when you look at its files.
        expectEqual(compared.values, [2, 3, 4, 5])
        #expect(workspace.opened.isEmpty && workspace.source.reviews.isEmpty)

        // GitHub doesn't answer any more, and it's all there.
        gates.now[4] = TestSignal()
        workspace.links.head = { _ in throw GitHubError.timedOut }
        page.open(try key(4))
        #expect(page.files.changes == .none)
        page.files.loadOnce()
        await waitUntil { page.files.changes == .shown }
        #expect(page.count(.files) == 3 && compared.values.count { $0 == 4 } == 1)
    }

    // The scope is the one it opens with, and a review of yours that's come since makes another.
    @Test func itsComparedAsItOpens() async throws {
        workspace.reviewed = [try key(2)]
        page.start()
        defer { page.stop() }
        try await areMade(1, 2, 3, 4, 5)
        expectEqual(workspace.asked, [.all, .sinceReview, .all, .all, .all])
        await isDone()
        workspace.source.reviews[try key(3), default: SavedReview()].unreadReview = Workspace.now
        workspace.reviewed.insert(try key(3))
        await workspace.poll()
        try await areMade(3)
        await isDone()
        expectEqual(compared.values, [1, 2, 3, 4, 5, 3])
        expectEqual(workspace.asked.last, .sinceReview)
    }

    // A push, a target that went on, and one that's new. The rest is still right.
    @Test func onlyWhatChangedIsComparedAgain() async throws {
        try list([1, 2, 3, 4])
        workspace.head.tip = try Workspace.facts(try key(1)).tip
        page.start()
        defer { page.stop() }
        try await areMade(1, 2, 3, 4)
        await workspace.poll()
        await isDone()
        expectEqual(compared.values, [1, 2, 3, 4])

        let (head, talk) = (workspace.head, workspace.links.now)
        let pushed = try #require(CommitID(String(repeating: "c", count: 40)))
        workspace.links.head = { pr in
            var now = head
            if pr.number == 2 { now.read.head = pushed }
            if pr.number == 3 { now.tip = pushed }
            return now
        }
        workspace.links.now = { pr, head in
            let now = try await talk(pr, head)
            return PRNow(
                key: pr, head: now.head, target: now.target, tip: head.tip ?? now.tip)
        }
        try list([1, 2, 3, 4, 5], changed: [2, 3, 4])
        await workspace.poll()
        try await areMade(5)
        await isDone()
        expectEqual(compared.values, [1, 2, 3, 4, 2, 3, 5])
    }

    // Git was too slow for some of it. It isn't tried at every look, as that can take minutes.
    @Test func aSlowOneIsOnlyTriedOnce() async throws {
        workspace.unread = ["Sources/File0.swift"]
        page.start()
        defer { page.stop() }
        await waitUntil { compared.values.count == 5 }
        await isDone()
        await workspace.poll()
        await isDone()
        #expect(try compared.values.count == 5 && !isMade(1))
    }

    // More than there's room for, and ones that are too large to make for nothing.
    @Test func theLargeOnesAndTheEndOfALongListAreLeftOut() async throws {
        try list(Array(1...(FilesAhead.most + 5))) { row in
            switch row.id.number {
            case 2: row.size = .init(added: FilesAhead.mostLines, removed: 1, files: 3)
            case 3: row.size = .init(added: 1, removed: 1, files: FilesAhead.mostFiles + 1)
            default: row.size = .init(added: FilesAhead.mostLines, removed: 0, files: 3)
            }
        }
        page.start()
        defer { page.stop() }
        await waitUntil { compared.values.count == FilesAhead.most }
        await isDone()
        expectEqual(compared.values, [1] + Array(4...(FilesAhead.most + 2)))
        // What you open yourself is kept as well.
        page.open(try key(2))
        page.files.loadOnce()
        await page.files.loading?.value
        #expect(try isMade(2) && isMade(1))
    }

    // MARK: - What goes first

    @Test func whatYouOpenNeverWaits() async throws {
        gates.now[1] = TestSignal()
        page.start()
        defer { page.stop() }
        await waitUntil { ahead.running != nil && page.facts.isIdle }
        page.open(try key(3))
        page.files.loadOnce()
        await page.files.loading?.value
        #expect(page.files.changes == .shown && compared.values == [3])
        gates.now[1]?.send()
        try await areMade(1, 2, 4, 5)
        expectEqual(compared.values, [3, 1, 2, 4, 5])
    }

    // It's the same work, so it isn't done twice.
    @Test func openingTheOneThatsBeingMadeJoinsIt() async throws {
        gates.now[1] = TestSignal()
        page.start()
        defer { page.stop() }
        await waitUntil { ahead.running != nil && page.facts.isIdle }
        page.open(try key(1))
        page.files.loadOnce()
        #expect(page.files.changes == .loading)
        gates.now[1]?.send()
        await page.files.loading?.value
        expectEqual(page.files.changes, .shown)
        try await areMade(2, 3, 4, 5)
        expectEqual(compared.values, [1, 2, 3, 4, 5])
    }

    // The network is gone or GitHub has had enough. The one that met it goes last the next time.
    @Test func anErrorEndsItUntilTheNextLook() async throws {
        gates.errors[2] = RepoError.git("could not resolve host")
        page.start()
        defer { page.stop() }
        try await areMade(1)
        await isDone()
        expectEqual(compared.values, [1])
        await workspace.poll()
        try await areMade(3, 4, 5)
        await isDone()
        expectEqual(compared.values, [1, 3, 4, 5])
        gates.errors = [:]
        await workspace.poll()
        try await areMade(2)
    }

    // The window that opens next has a page of its own.
    @Test func closingTheWindowStopsItAndKeepsWhatsThere() async throws {
        gates.now[3] = TestSignal()
        page.start()
        try await areMade(1, 2)
        await waitUntil { page.facts.isIdle }
        page.stop()
        gates.now[3]?.send()
        gates.now = [:]
        for _ in 0..<20 { await Task.yield() }
        #expect(try !isMade(3) && compared.values == [1, 2])

        let next = ReviewPage(
            links: workspace.links, clock: workspace.clock, now: { Workspace.now }, zone: .gmt)
        next.open(try key(2))
        next.files.loadOnce()
        await next.files.loading?.value
        #expect(next.files.changes == .shown && compared.values == [1, 2])
        next.start()
        try await areMade(3, 4, 5)
        next.stop()
        // Somebody else signed in, who may not even see the same ones.
        workspace.source.list.account = "user-a"
        page.facts.follow()
        workspace.source.list.account = "user-b"
        page.facts.follow()
        expectEqual(workspace.links.kept.comparedCount, 0)
    }

    // MARK: - The repositories

    // The list has them by name when nothing else tells them apart.
    private func repositories(_ names: [String]) throws -> [PRQueueRow] {
        try names.enumerated().map { at, name in
            var row = try Workspace.row(at + 1)
            row.id = try #require(PRKey(text: "owner/\(name)#\(at + 1)"))
            return row
        }
    }

    // It's the slowest there is, so it waits for everything else, and then it's one at a time.
    @Test func aMissingRepositoryIsCopiedLast() async throws {
        workspace.source.list.queue = PRQueue(try repositories(["a", "b", "c", "b"]))
        let gate = TestSignal()
        var here: Set<String> = ["c"]
        gates.isHere = { here.contains($0.repo.name) }
        workspace.links.canCopyAhead = { _ in true }
        workspace.links.copyAhead = { [copied] pr in
            copied.record(pr.repo.name)
            if pr.repo.name == "a" { _ = await gate.value(within: testWaitLimit) }
            here.insert(pr.repo.name)
        }
        page.start()
        defer { page.stop() }
        await waitUntil { copied.values == ["a"] }
        #expect(page.facts.isIdle && compared.values == [3])
        gate.send()
        await waitUntil { compared.values.count == 4 }
        expectEqual(copied.values, ["a", "b"])
        expectEqual(compared.values, [3, 1, 2, 4])
    }

    // One that has just failed waits, and so does everything while somebody else copies one.
    @Test func aRepositoryIsOnlyCopiedWhenItMay() async throws {
        workspace.source.list.queue = PRQueue(try repositories(["a", "b", "c"]))
        gates.isHere = { _ in false }
        workspace.links.canCopyAhead = { $0.repo.name != "a" }
        workspace.links.copyAhead = { [copied] pr in
            copied.record(pr.repo.name)
            throw RepoError.cancelled
        }
        page.start()
        defer { page.stop() }
        await waitUntil { copied.values == ["b"] }
        await isDone()
        // The next look tries again, and that one goes last.
        await workspace.poll()
        await waitUntil { copied.values.count == 2 }
        await isDone()
        expectEqual(copied.values, ["b", "c"])
        #expect(compared.values.isEmpty)
    }
}
