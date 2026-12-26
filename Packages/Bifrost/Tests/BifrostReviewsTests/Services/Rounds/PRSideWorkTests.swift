// What runs on a PR beside its rounds (PRSideWork): who counts as busy, and what every end does.
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// Work of one kind that goes on until the test ends it.
@MainActor
struct HeldWork {
    let owner: PRSideWork, kind: SideWork, pr: PRKey
    let gate = TestGate()

    func end() async {
        gate.openAll()
        await owner.waitForEnd(of: kind, on: pr)
    }
}

extension PRSideWork {
    func runs(_ kind: SideWork, on pr: PRKey) -> Bool { running(on: pr).contains(kind) }

    func hold(_ kind: SideWork, on pr: PRKey) -> HeldWork {
        let held = HeldWork(owner: self, kind: kind, pr: pr)
        start(kind, on: pr) { [gate = held.gate] in await gate.pass() }
        return held
    }
}

@MainActor @Suite("what runs on a PR beside its rounds", .testTimeLimit)
struct PRSideWorkTests {
    private let pr: PRKey, other: PRKey

    init() throws {
        pr = try ReviewData.pr()
        other = try #require(PRKey(text: "Owner-A/Repo-A#8"))
    }

    @Test func itsOnlyInTheWayOnItsOwnPR() async {
        let works = PRSideWork(changed: {}, ended: { _, _ in })
        let own = works.hold(.ownRequest, on: pr)
        #expect(works.isBusy(pr))
        #expect(!works.isBusy(other))
        #expect(!works.isBusy(pr, except: [.ownRequest]))
        #expect(works.isBusy(pr, except: [.apply, .discard, .cleanUp]))
        await own.end()
        #expect(!works.isBusy(pr))
    }

    // A round that waits for it starts at its end, whichever kind it is, so the end is told every
    // time and only once nothing is in the way any more.
    @Test(arguments: SideWork.allCases)
    func everyEndIsTold(_ kind: SideWork) async throws {
        let ends = Recorder<String>()
        var works: PRSideWork?
        let made = PRSideWork(
            changed: {},
            ended: { ends.record("\($0) \($1.text), busy: \(works?.isBusy($1) == true)") })
        works = made
        await expectEqual(made.start(kind, on: pr) { 7 }.value, 7)
        expectEqual(ends.values, ["\(kind) \(pr.text), busy: false"])
    }

    @Test func anApplyHasItsItemsWhileItRuns() async throws {
        let works = PRSideWork(changed: {}, ended: { _, _ in })
        let (gate, item) = (TestGate(), try ReviewData.node("PRRT_1"))
        let task = works.start(.apply, on: pr, items: [item]) { await gate.pass() }
        expectEqual(works.applying(pr), [item])
        #expect(works.applying(other).isEmpty)
        gate.openAll()
        await ended(task)
        #expect(works.applying(pr).isEmpty)
    }

    // A discard or a clean-up that stopped halfway would leave the copy in between, so a stop only
    // cancels the two that go on at the next start. It waits for all four.
    @Test func aStopLetsTheOnesInTheCopyEnd() async {
        let works = PRSideWork(changed: {}, ended: { _, _ in })
        let (gate, cancelled) = (TestGate(), Recorder<SideWork>())
        for kind in SideWork.allCases {
            works.start(kind, on: pr) {
                await gate.pass()
                if Task.isCancelled { cancelled.record(kind) }
            }
        }
        works.stop()
        gate.openAll()
        await works.waitForEnd()
        #expect(!works.isBusy(pr))
        expectEqual(Set(cancelled.values), [.ownRequest, .apply])
    }
}
