import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import Heimdall

// The Event log's records of how a module's run ended (docs/behaviour/modules.md, "The log").

@Suite("records of the modules")
struct ModuleRecordsTests {
    // The words are the ones of the panel, with the module's name in them. Only a host that
    // wouldn't start is Bifrost's own failure.
    @Test func aRunThatEndedBadlySaysWhichModuleAndWhy() throws {
        let crash = try #require(
            RuntimeEnd.crashed(.exited(5)).record(of: "team-radar", named: "Team Radar"))
        expectEqual(crash.text, "Team Radar stopped unexpectedly.")
        expectEqual(crash.why, "Stopped unexpectedly with exit code 5.")
        #expect(crash.fault == .outside && crash.task.about == .module("team-radar"))
        let unsafe = try #require(
            RuntimeEnd.failedToStart(.sandbox).record(of: "team-radar", named: "Team Radar"))
        expectEqual(unsafe.text, "Bifrost couldn't start Team Radar safely, so it didn't run it.")
        expectEqual(unsafe.fault, .bifrost)
        #expect(RuntimeEnd.stopped.record(of: "team-radar", named: "Team Radar") == nil)
    }

    // The memory it had is another number each time, so it stays out of what makes two the same.
    @Test func tooMuchMemoryTwiceIsTheSameThing() {
        let ends = [UInt64(600), 700].map { RuntimeEnd.overMemory($0 * 1_048_576) }
        let records = ends.map { $0.record(of: "a", named: "A") }
        expectEqual(records.map { $0?.why }, [nil, nil])
        expectEqual(records.map { $0?.detail }, ends.map(\.logLine))
    }

    // An update this Bifrost can't run isn't about the version that runs, so a start of that one
    // doesn't close it. Whether a module of another ID runs doesn't either.
    @MainActor
    @Test func aModuleThatStartsLeavesTheRecordOfItsUpdate() throws {
        let log = TestLog(wrong: .fitting("a"), .updating("a"), .running("b"))
        log.writer.worked(.fitting("a"))
        log.writer.worked(.running("a"))
        expectEqual(log.problems.map(\.task), [.updating("a"), .running("b")])
    }
}
