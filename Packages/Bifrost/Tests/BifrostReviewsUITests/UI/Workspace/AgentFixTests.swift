// Fix with Huginn as you use it in Checks: when it's there, what it says, and that a press asks
// once for the commit that's up. The round itself is in CIAskJourneyTests.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("Fix with Huginn in Checks", .testTimeLimit)
struct AgentFixTests {
    @MainActor
    final class Fixture {
        let workspace: Workspace
        let asked = Recorder<CommitID>()
        // Why the rounds say it can't, and what a press gives back.
        var off: CIAskOff?
        var answer: CIAskOff?
        var hold: CheckedContinuation<Void, Never>?
        var holds = false
        var fix: AgentFix { workspace.page.agentFix }

        init(_ off: CIAskOff? = nil, author: String? = nil) async throws {
            workspace = try Workspace()
            self.off = off
            workspace.links.fixer = { [weak self] in
                CheckFixer(
                    off: { _, _ in self?.off },
                    start: { _, head in
                        guard let self else { return nil }
                        self.asked.record(head)
                        // Only the first one, as a second one that got through has to come
                        // back for the test to say so.
                        if self.holds, self.hold == nil {
                            await withCheckedContinuation { self.hold = $0 }
                        }
                        return self.answer
                    })
            }
            workspace.source.list.account = "user-a"
            workspace.head.read.author = author ?? "User-A"
            workspace.head.read.checks = HeadChecks(
                rollup: .failing, checks: [try CheckLogsTests.check(11)], onHead: true)
            workspace.page.open(try Workspace.key(1))
            _ = try await workspace.page.facts.headRead?.value
        }
    }

    @Test func aPressAsksForTheCommitThatsUp() async throws {
        let f = try await Fixture()
        #expect(f.fix.isOffered && f.fix.canPress && f.fix.note == nil)
        await f.fix.press()
        expectEqual(f.asked.values, [f.workspace.head.read.head])
        #expect(f.fix.note == nil && f.fix.starting.isEmpty)
    }

    @Test func whyItsOff() async throws {
        let f = try await Fixture(.fork)
        #expect(f.fix.isOffered && !f.fix.canPress)
        expectEqual(f.fix.note, .fork)
        await f.fix.press()
        #expect(f.asked.values.isEmpty)
    }

    @Test func itsOnlyThereForYouWithAnAgent() async throws {
        let other = try await Fixture(author: "somebody-else")
        #expect(!other.fix.isOffered && !other.fix.canPress)
        await other.fix.press()
        #expect(other.asked.values.isEmpty)
        let f = try await Fixture()
        f.workspace.links.fixer = { nil }
        #expect(!f.fix.isOffered && !f.fix.canPress)
    }

    @Test func twoPressesAskOnce() async throws {
        let f = try await Fixture()
        f.holds = true
        let first = Task { await f.fix.press() }
        await waitUntil { f.hold != nil }
        #expect(!f.fix.canPress)
        await f.fix.press()
        f.hold?.resume()
        await first.value
        expectEqual(f.asked.values.count, 1)
    }

    // What the press found stays with its pull request, and another press is up to you.
    @Test func aPressThatStartedNothing() async throws {
        let f = try await Fixture()
        f.answer = .failed(.timedOut)
        await f.fix.press()
        expectEqual(f.fix.note, .failed(.timedOut))
        #expect(f.fix.canPress)
        expectEqual(f.asked.values.count, 1)
        f.workspace.page.open(try Workspace.key(2))
        #expect(f.fix.note == nil)
        f.workspace.page.open(try Workspace.key(1))
        expectEqual(f.fix.note, .failed(.timedOut))
        // It was about that commit.
        f.workspace.head.read.head = try #require(CommitID(String(repeating: "c", count: 40)))
        await f.workspace.poll()
        #expect(f.fix.isOffered && f.fix.note == nil)
    }

    // You go on to another one while it's on its way. That one has its own button, and the first
    // still says how it went.
    @Test func aPressGoesOnWithoutYou() async throws {
        let f = try await Fixture()
        (f.holds, f.answer) = (true, .busy)
        let first = Task { await f.fix.press() }
        await waitUntil { f.hold != nil }
        f.workspace.page.open(try Workspace.key(2))
        _ = try await f.workspace.page.facts.headRead?.value
        #expect(f.fix.canPress)
        f.hold?.resume()
        await first.value
        #expect(f.fix.note == nil)
        f.workspace.page.open(try Workspace.key(1))
        expectEqual(f.fix.note, .busy)
    }
}
