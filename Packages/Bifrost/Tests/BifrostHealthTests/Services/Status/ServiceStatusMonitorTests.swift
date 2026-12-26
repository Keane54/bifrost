// The monitor of the status pages (docs/behaviour/health.md, "Service status"). Safety: the
// fetcher is a fake that answers from the files of Fixtures, so no test reaches the network. The
// clock is a manual clock.
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostHealth

private let start = wall(2026, 11, 18, 10, 5)

// Answers each URL with one file, or with no answer, and counts the requests.
private final class FakeFetcher: StatusFetcher {
    private let state = Mutex<(answering: Bool, urls: [URL])>((true, []))

    var requests: [URL] { state.withLock { $0.urls } }
    func setAnswering(_ on: Bool) { state.withLock { $0.answering = on } }

    func fetch(_ url: URL) async -> Data? {
        let on = state.withLock { s in
            s.urls.append(url)
            return s.answering
        }
        guard on else { return nil }
        let name =
            url.lastPathComponent == "status.json"
            ? "status-minor.json"
            : url.lastPathComponent == "components.json"
                ? "components-all-operational.json" : "incidents-none.json"
        return try? fixture(name)
    }
}

// A fetcher that waits on its own clock until a cancel, so a check can still run at a stop.
private struct HangingFetcher: StatusFetcher {
    let clock: ManualClock

    func fetch(_ url: URL) async -> Data? {
        try? await clock.sleep(for: .seconds(1000))
        return nil
    }
}

@MainActor
private struct Fixture {
    let clock = ManualClock()
    let fetcher = FakeFetcher()
    let events: AsyncStream<HealthEvent>
    let monitor: ServiceStatusMonitor

    init(fetcher: (any StatusFetcher)? = nil) {
        let (reporter, events) = HealthReporter.make()
        self.events = events
        monitor = ServiceStatusMonitor(
            fetcher: fetcher ?? self.fetcher, health: reporter, clock: clock, now: { start })
    }

    // The requests of one check: status, components (not for Sentry) and incidents of each
    // service.
    static let requestsOfOneCheck = 3 + 3 + 2
}

@MainActor
@Suite("service status monitor")
struct ServiceStatusMonitorTests {
    // Wait for the end of the check that runs.
    private func checked(_ f: Fixture) async { await f.monitor.checkTask?.value }

    @Test func thePanelGetsACheckAtOnceAndThenOneEachMinute() async throws {
        let f = Fixture()
        let one = Fixture.requestsOfOneCheck
        let panels = ServiceStatusPanels(
            monitor: f.monitor, metrics: { CanvasMetrics(interfaceScale: 100) }, clock: f.clock,
            now: { start })
        #expect(f.monitor.services.allSatisfy { $0.level == .unknown && $0.checkedAt == nil })
        f.monitor.start()
        f.monitor.start()
        // Nobody can see the panel, so nothing is read, whatever the time.
        #expect(f.monitor.checkTask == nil && f.monitor.timerTask == nil)
        f.monitor.panelShown(true)
        f.monitor.panelShown(true)
        await checked(f)
        expectEqual(f.fetcher.requests.count, one)
        expectEqual(f.monitor.services.map(\.id), ServiceID.allCases)
        // The components of Claude and GitHub are fine, so they replace the minor indicator.
        expectEqual(f.monitor.services.map(\.level), [.none, .none, .minor])
        #expect(f.monitor.services.allSatisfy { $0.checkedAt == start })
        expectEqual(panels.model.services, f.monitor.services)
        expectEqual(panels.model.checkedAt, start)
        // The next check comes 60 s after the end of this check, not before.
        await f.clock.waitForSleepers(exactly: 1)
        f.clock.advance(by: .seconds(59))
        expectEqual(f.fetcher.requests.count, one)
        f.clock.advance(by: .seconds(1))
        await f.monitor.timerTask?.value
        await checked(f)
        expectEqual(f.fetcher.requests.count, 2 * one)
        f.monitor.stop()
    }

    // A panel that shows before the start gets its check at the start.
    @Test func aPanelThatShowsBeforeTheStartIsCheckedAtTheStart() async {
        let f = Fixture()
        f.monitor.panelShown(true)
        #expect(f.monitor.checkTask == nil)
        f.monitor.start()
        await checked(f)
        expectEqual(f.fetcher.requests.count, Fixture.requestsOfOneCheck)
        f.monitor.stop()
    }

    // A panel that nobody can see is read no more and keeps its values. Showing it again within a
    // minute waits for the rest of that minute, and later it checks at once.
    @Test func aHiddenPanelReadsNothingAndKeepsItsValues() async {
        let f = Fixture()
        let one = Fixture.requestsOfOneCheck
        f.monitor.start()
        f.monitor.panelShown(true)
        await checked(f)
        let values = f.monitor.services
        f.monitor.panelShown(false)
        #expect(f.monitor.timerTask == nil)
        f.clock.advance(by: .seconds(20))
        f.monitor.panelShown(true)
        #expect(f.monitor.checkTask == nil)
        await f.clock.waitForSleepers(exactly: 1)
        expectEqual(f.clock.nextDeadline?.offset, .seconds(60))
        f.monitor.panelShown(false)
        f.clock.advance(by: .seconds(3600))
        expectEqual(f.fetcher.requests.count, one)
        expectEqual(f.monitor.services, values)
        f.monitor.panelShown(true)
        expectEqual(f.monitor.services, values)
        await checked(f)
        expectEqual(f.fetcher.requests.count, 2 * one)
        f.monitor.stop()
    }

    // Calls of modules at the same time share one check, and calls within a minute of it start
    // none. With no panel, no timer follows and the health log hears nothing.
    @Test func theCallsOfModulesShareOneCheckAMinute() async {
        let f = Fixture()
        let one = Fixture.requestsOfOneCheck
        f.monitor.start()
        async let first = f.monitor.fresh()
        async let second = f.monitor.fresh()
        let both = await [first, second]
        #expect(both.allSatisfy { $0.map(\.level) == [.none, .none, .minor] })
        for _ in 1...5 { _ = await f.monitor.fresh() }
        expectEqual(f.fetcher.requests.count, one)
        #expect(f.monitor.timerTask == nil)
        f.clock.advance(by: .seconds(60))
        _ = await f.monitor.fresh()
        expectEqual(f.fetcher.requests.count, 2 * one)
        var events = f.events.makeAsyncIterator()
        f.monitor.stop()
        await expectEqual(events.next(), .stopped(.serviceStatus))
    }

    // A page that doesn't answer makes its service unknown for a module, as the panel says "No
    // data", also when an earlier check had an answer. Asking again gives no second check.
    @Test func aFailedCheckGivesAModuleUnknown() async {
        let f = Fixture()
        f.monitor.start()
        await expectEqual(f.monitor.fresh().map(\.level), [.none, .none, .minor])
        f.fetcher.setAnswering(false)
        f.clock.advance(by: .seconds(60))
        let failed = await f.monitor.fresh()
        #expect(failed.allSatisfy { $0.level == .unknown })
        expectEqual(failed, f.monitor.services)
        let requests = f.fetcher.requests.count
        _ = await f.monitor.fresh()
        expectEqual(f.fetcher.requests.count, requests)
        f.monitor.stop()
    }

    // Just after a wake no page answers. The panel keeps what it had for that one check, and asks
    // again after 10 s. When that has no answer either, it says so, and the minute is back.
    @Test func theValuesOutliveOneFailedCheck() async {
        let f = Fixture()
        f.monitor.start()
        f.monitor.panelShown(true)
        await checked(f)
        let values = f.monitor.services
        func next(after time: Duration) async {
            await f.clock.waitForSleepers(exactly: 1)
            f.clock.advance(by: time)
            await f.monitor.timerTask?.value
            await checked(f)
        }
        f.fetcher.setAnswering(false)
        await next(after: ServiceStatusMonitor.interval)
        expectEqual(f.fetcher.requests.count, Fixture.requestsOfOneCheck + 3)
        expectEqual(f.monitor.services, values)
        await next(after: ServiceStatusMonitor.retry)
        #expect(f.monitor.services.allSatisfy { $0.level == .unknown })
        await f.clock.waitForSleepers(exactly: 1)
        let wait = f.clock.nextDeadline.map { $0.offset - f.clock.now.offset }
        expectEqual(wait, ServiceStatusMonitor.interval)
        f.fetcher.setAnswering(true)
        await next(after: ServiceStatusMonitor.interval)
        expectEqual(f.monitor.services.map(\.level), values.map(\.level))
        f.monitor.stop()
    }

    @Test func eachCheckReachesTheHealthStream() async {
        let f = Fixture()
        var events = f.events.makeAsyncIterator()
        f.fetcher.setAnswering(false)
        f.monitor.panelShown(true)
        f.monitor.start()
        await f.monitor.checkTask?.value
        await expectEqual(events.next(), .poll(.serviceStatus, .failed))
        // A check with no answer asks only for status.json of each service.
        expectEqual(f.fetcher.requests.count, 3)
        #expect(f.monitor.services.allSatisfy { $0.level == .unknown && $0.checkedAt == start })
        f.fetcher.setAnswering(true)
        await f.clock.waitForSleepers(exactly: 1)
        f.clock.advance(by: ServiceStatusMonitor.interval)
        await f.monitor.timerTask?.value
        await f.monitor.checkTask?.value
        await expectEqual(events.next(), .poll(.serviceStatus, .ok))
        // Nobody can see the panel any more, so an old failure is no reason in Performance.
        f.monitor.panelShown(false)
        await expectEqual(events.next(), .stopped(.serviceStatus))
        f.monitor.stop()
    }

    @Test func aStopEndsTheChecks() async {
        let f = Fixture()
        var events = f.events.makeAsyncIterator()
        f.monitor.panelShown(true)
        f.monitor.start()
        await f.monitor.checkTask?.value
        await expectEqual(events.next(), .poll(.serviceStatus, .ok))
        await f.clock.waitForSleepers(exactly: 1)
        f.monitor.stop()
        await expectEqual(events.next(), .stopped(.serviceStatus))
        await f.clock.waitUntilNoSleepers()
        f.clock.advance(by: .seconds(600))
        #expect(f.monitor.timerTask == nil)
        expectEqual(f.fetcher.requests.count, Fixture.requestsOfOneCheck)
        // A second stop tells nothing. A new start checks again.
        f.monitor.stop()
        f.monitor.start()
        await f.monitor.checkTask?.value
        expectEqual(f.fetcher.requests.count, 2 * Fixture.requestsOfOneCheck)
        await expectEqual(events.next(), .poll(.serviceStatus, .ok))
        f.monitor.stop()
    }

    @Test func aStopDuringACheckChangesNothing() async {
        let fetchClock = ManualClock()
        let f = Fixture(fetcher: HangingFetcher(clock: fetchClock))
        var events = f.events.makeAsyncIterator()
        f.monitor.panelShown(true)
        f.monitor.start()
        await fetchClock.waitForSleepers(3)
        let task = f.monitor.checkTask
        f.monitor.stop()
        await expectEqual(events.next(), .stopped(.serviceStatus))
        await task?.value
        // The cancelled check did not set the list, tell the health log or start a timer.
        #expect(f.monitor.services.allSatisfy { $0.checkedAt == nil })
        #expect(f.monitor.timerTask == nil)
        #expect(f.monitor.checkTask == nil)
    }
}
