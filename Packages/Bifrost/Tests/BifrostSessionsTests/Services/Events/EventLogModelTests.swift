import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// The one Event log of the app (docs/behaviour/panels.md, The Event log): the read of the events
// of the registry, the lines at the time of now, and the entries that the panel
// shows, which change at most once each 250 ms.

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
@Suite("event log model")
struct EventLogModelTests {
    @Test func theModelReadsEachEventOfTheStream() async {
        let clock = ManualClock()
        let model = EventLogModel(clock: clock)
        let (events, send) = AsyncStream.makeStream(of: HookEvent.self)
        model.read(events)
        send.yield(HookEvent(.userPromptSubmit, "s1", at: 1))
        await waitUntil { model.entries.count == 1 }
        send.yield(HookEvent(.preToolUse, "s1", at: 2, toolName: "Bash"))
        send.yield(HookEvent(.stop, "s2", at: 3))
        send.finish()
        await model.readTask?.value
        expectEqual(model.entries.count, 1)
        await clock.waitForSleepers(1)
        clock.advance(by: EventBatcher.gap)
        await waitUntil { model.entries.count == 3 }
        expectEqual(
            model.entries.map(LogView.text), ["UserPromptSubmit", "PreToolUse (Bash)", "Stop"])
        expectEqual(model.entries.map(\.tool), [nil, "Bash", nil])
    }

    @Test func aLineHasTheTimeOfNow() {
        let model = EventLogModel(clock: ManualClock(), now: { start })
        model.line("Merged.", from: .github)
        expectEqual(
            model.entries,
            [
                LogEntry(
                    seq: 1, at: start.millisecondsSince1970, notice: "Merged.", from: .github)
            ])
    }

    @Test func theEntriesChangeAtMostOnceEach250ms() async {
        let clock = ManualClock()
        let model = EventLogModel(clock: clock, now: { start })
        let changes = Recorder(following: Observations { model.entries.count })
        await waitUntil { changes.values == [0] }
        model.line("First.")
        await waitUntil { changes.values == [0, 1] }
        for i in 0..<20_000 { model.append([HookEvent(.postToolUse, "s1", at: i)]) }
        model.line("A line.")
        await clock.waitForSleepers(1)
        expectEqual(model.entries.count, 1)
        clock.advance(by: EventBatcher.gap)
        // The newest 5,000 events, and the two lines of Bifrost.
        await waitUntil { changes.values == [0, 1, 5002] }
        expectEqual(model.entries.last?.kind, .notice("A line."))
        changes.stop()
    }

    @Test func theWriterWritesAFailureAndSaysWhenItsOver() async {
        let clock = ManualClock()
        let model = EventLogModel(clock: clock, now: { start })
        let task = LogTask(.dailyUpdate, "Writing the drafts")
        let writer = model.writer
        writer.record(LogRecord(task, fault: .agent, "The agent wrote no drafts."))
        #expect(model.entries.first?.run?.worked == nil)
        writer.worked(task)
        await clock.waitForSleepers(1)
        clock.advance(by: EventBatcher.gap)
        await waitUntil { model.entries.first?.run?.worked == start.millisecondsSince1970 }
        expectEqual(model.entries.count, 1)
    }

    @Test func afterAStopTheEntriesDoNotChange() async {
        let clock = ManualClock()
        let model = EventLogModel(clock: clock, now: { start })
        model.line("First.")
        model.line("Second.")
        model.stop()
        clock.advance(by: .seconds(1))
        model.line("Third.")
        expectEqual(model.entries.map(\.kind), [.notice("First.")])
    }
}
