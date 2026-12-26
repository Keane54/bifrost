import BifrostFoundation
import Foundation
import Observation

// Checks the status pages of the services that Claude Code depends on (docs/behaviour/health.md,
// "Service status") while somebody wants to know: once when the panel shows, then 60 s after the
// end of the last check for as long as it shows, and at a module's call. None of them checks within
// 60 s of the last check. One check reads the three pages, and serves everybody who waits. A check
// never starts while another check runs. While the panel shows, a check tells the health log how it
// went: failed when no page answered, else ok. The end of the show and a stop tell it that the poll
// stopped, so an old failure doesn't stay a reason.
//
// Just after a wake, or when one page is slow, a check gets no answer though nothing changed. So a
// service that had values keeps them for one failed check while the panel shows, and the next check
// comes sooner.
//
// A check runs as one task. A stop cancels it, so an old check changes nothing.
@MainActor
@Observable
package final class ServiceStatusMonitor {
    package static let interval = Duration.seconds(60)
    // The time to the next check when a service kept its values.
    static let retry = Duration.seconds(10)

    // The state of each service, in the order of ServiceID.allCases.
    package private(set) var services = ServiceID.allCases.map(ServiceStatus.unchecked)

    private enum Phase {
        case stopped
        // On, and no check runs. The timer waits for the next check while the panel shows.
        case waiting
        // On, and this check runs.
        case checking(Task<Void, Never>)
    }

    @ObservationIgnored private let fetcher: any StatusFetcher
    @ObservationIgnored private let health: HealthReporter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let timeline: Timeline
    @ObservationIgnored private let timer: TimerSlot
    @ObservationIgnored private var phase = Phase.stopped
    // True while somebody can see the panel.
    @ObservationIgnored private var shows = false
    // The end of the last check on the timeline.
    @ObservationIgnored private var checkedAt: Duration?
    // The services that the last check had no answer of, and that kept their values.
    @ObservationIgnored private var kept: Set<ServiceID> = []

    package init(
        fetcher: any StatusFetcher, health: HealthReporter, clock: any Clock<Duration>,
        now: @escaping () -> Date
    ) {
        self.fetcher = fetcher
        self.health = health
        self.now = now
        timeline = Timeline(clock)
        timer = TimerSlot(clock: clock)
    }

    // The task of the check that runs, or nil. A test waits for it.
    package var checkTask: Task<Void, Never>? {
        if case .checking(let task) = phase { task } else { nil }
    }

    // The task of the timer of the next check, or nil. A test waits for it.
    package var timerTask: Task<Void, Never>? { timer.task }

    // Allow the checks. A panel that shows already gets one now. A second call does nothing.
    package func start() {
        guard case .stopped = phase else { return }
        phase = .waiting
        next()
    }

    // The panel shows, or nobody can see it any more. The list keeps its values, so a panel that
    // shows again has something to show until the check ends.
    package func panelShown(_ shows: Bool) {
        guard shows != self.shows else { return }
        self.shows = shows
        guard shows else {
            timer.stop()
            health.record(.stopped(.serviceStatus))
            return
        }
        next()
    }

    // The services for a module: the values of the last check when that ended less than a minute
    // ago, else of a new check. All the calls that come during a check wait for that one. A service
    // that gave no answer is unknown, as in the panel.
    package func fresh() async -> [ServiceStatus] {
        if untilDue == .zero { check() }
        await checkTask?.value
        return services
    }

    // End the checks. A check that runs changes nothing more. The list keeps its last values.
    package func stop() {
        if case .stopped = phase { return }
        if case .checking(let task) = phase { task.cancel() }
        phase = .stopped
        timer.stop()
        health.record(.stopped(.serviceStatus))
    }

    // The time until the next check may start.
    private var untilDue: Duration {
        let wait = kept.isEmpty ? Self.interval : Self.retry
        return checkedAt.map { max(.zero, $0 + wait - timeline.now()) } ?? .zero
    }

    // While the panel shows: check now, or when the next check is due.
    private func next() {
        guard case .waiting = phase, shows else { return }
        let wait = untilDue
        if wait == .zero {
            check()
        } else {
            timer.start(after: wait) { [weak self] in self?.check() }
        }
    }

    private func check() {
        guard case .waiting = phase else { return }
        timer.stop()
        phase = .checking(Task { [weak self] in await self?.run() })
    }

    private func run() async {
        let list = await readAll()
        // A stop cancelled this check, so it changes nothing.
        guard !Task.isCancelled else { return }
        let had = kept
        kept = []
        services = zip(services, list).map { old, new in
            guard shows, new.level == .unknown, old.level != .unknown, !had.contains(new.id)
            else { return new }
            kept.insert(new.id)
            return old
        }
        // A check fails only when no page answered.
        let answered = list.contains { $0.level != .unknown }
        if shows { health.record(.poll(.serviceStatus, answered ? .ok : .failed)) }
        checkedAt = timeline.now()
        phase = .waiting
        next()
    }

    // The three services at once, in the order of ServiceID.allCases.
    private func readAll() async -> [ServiceStatus] {
        let fetcher = fetcher
        let at = now()
        return await withTaskGroup(of: (Int, ServiceStatus).self) { group in
            for (index, id) in ServiceID.allCases.enumerated() {
                group.addTask { (index, await Self.read(id, with: fetcher, at: at)) }
            }
            var list = ServiceID.allCases.map(ServiceStatus.unchecked)
            for await (index, status) in group { list[index] = status }
            return list
        }
    }

    // One service: status.json first. With no answer, the service is unknown and the other two
    // pages stay unread. Else the components and the incidents are read at the same time.
    @concurrent
    nonisolated private static func read(
        _ id: ServiceID, with fetcher: any StatusFetcher, at now: Date
    ) async -> ServiceStatus {
        let urls = StatusPage.urls(id)
        let status = await fetcher.fetch(urls.status)
        guard status != nil else {
            return StatusPage.status(id, status: nil, components: nil, incidents: nil, now: now)
        }
        async let components = Self.fetch(urls.components, with: fetcher)
        async let incidents = Self.fetch(urls.incidents, with: fetcher)
        return StatusPage.status(
            id, status: status, components: await components, incidents: await incidents,
            now: now)
    }

    // One page, or no answer when the service has no such page.
    @concurrent
    nonisolated private static func fetch(_ url: URL?, with fetcher: any StatusFetcher) async
        -> Data?
    {
        guard let url else { return nil }
        return await fetcher.fetch(url)
    }
}
