import BifrostFoundation
import BifrostModuleHostCore

// A sample mode run's answer to discuss.json's call: the request only goes to the Event log, with
// the approved text after the module's id, which the hub's log puts in front, so nothing shows and
// the module gets null. The router gives Discuss no rate cap, as the desk holds a module to one
// request at a time, so with no desk here each request waits discussCooldown after the last, as
// the desk makes a module wait after a cancel, and one that comes sooner is discuss-too-soon and
// writes no line. A module that asks in a loop then can't flood the Event log.
@MainActor
package final class DiscussSamples: DiscussCalls {
    private let timeline: Timeline
    private let wait: Duration
    private let log: @Sendable (String) -> Void
    // When the last request went, on the timeline.
    private var last: Duration?

    // The clock and wait time the gap between two requests, as the desk's do. Nonisolated, so a
    // sample run's services, which aren't made on the main actor, can make it.
    package nonisolated init(
        clock: any Clock<Duration>, wait: Duration, log: @escaping @Sendable (String) -> Void
    ) {
        timeline = Timeline(clock)
        self.wait = wait
        self.log = log
    }

    package func discuss(title: String, cards: [DiscussCard], for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        let now = timeline.now()
        if let last, now - last < wait { return .failure(.discussTooSoon) }
        last = now
        log("Sample data: a Discuss request, \(title)")
        return .success(())
    }
}
