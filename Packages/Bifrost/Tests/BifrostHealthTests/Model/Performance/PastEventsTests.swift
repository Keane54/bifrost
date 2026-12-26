// A module the watchdog stopped, as the health log and the panel's reasons take it
// (docs/behaviour/health.md, "The health log").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostHealth

private let utc = TimeZone(identifier: "UTC") ?? .current
private let start = wall(2026, 12, 16, 9, 0)
private let time = EventTime(at: .seconds(5), wall: start)

@Suite("performance past events")
struct PastEventsTests {
    // The line is the only trace: nothing is kept, so there's no reason, the level stays as it
    // was and a Clear has nothing of it to remove.
    @Test func aModuleStopWritesOneLineAndNoReason() {
        var events = PastEvents()
        let memory = HealthEvent.moduleStopped(
            module: "ideas", why: .memory(300 * 1_048_576 + 1), cpuTime: .milliseconds(2_430))
        let hang = HealthEvent.moduleStopped(
            module: "ideas", why: .hang, cpuTime: .milliseconds(5_080))
        expectEqual(
            events.record(memory, online: true, at: time),
            "module stopped: ideas used 300 MB of memory (2.4 s of CPU)")
        expectEqual(
            events.record(hang, online: false, at: time),
            "module stopped: ideas wasn't responding (5.1 s of CPU)")
        expectEqual(events, PastEvents())
        let input = HealthInput(now: .seconds(10), wall: start, events: events, online: true)
        #expect(HealthChecks.reasons(input, zone: utc).isEmpty)
    }

    // The memory is in whole MB rounded down, as the Event log's line has it, and the CPU time
    // has one decimal, so a host killed within its first second still shows what it used. With
    // no read of the CPU time the bracket goes.
    @Test func theLineRoundsLikeTheEventLog() {
        expectEqual(
            HealthText.moduleStopped(
                "example-module", why: .memory(1_048_575 + 256 * 1_048_576),
                cpuTime: .milliseconds(140)),
            "module stopped: example-module used 256 MB of memory (0.1 s of CPU)")
        expectEqual(
            HealthText.moduleStopped("ideas", why: .hang, cpuTime: .seconds(61)),
            "module stopped: ideas wasn't responding (61.0 s of CPU)")
        expectEqual(
            HealthText.moduleStopped("ideas", why: .busy, cpuTime: .milliseconds(58_400)),
            "module stopped: ideas kept a processor core busy (58.4 s of CPU)")
        expectEqual(
            HealthText.moduleStopped("ideas", why: .memory(268_435_457), cpuTime: nil),
            "module stopped: ideas used 256 MB of memory")
        expectEqual(
            HealthText.moduleStopped("ideas", why: .hang, cpuTime: nil),
            "module stopped: ideas wasn't responding")
    }
}
