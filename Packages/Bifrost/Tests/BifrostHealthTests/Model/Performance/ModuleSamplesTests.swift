// The module group of a sample: the hosts and job CLIs Bifrost runs for modules, kept apart from
// Bifrost's own use (docs/behaviour/health.md, "Performance").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostHealth

private let utc = TimeZone(identifier: "UTC") ?? .current

// The app at 300 MB with no CPU, and each module process with its memory in MB and its CPU time
// in seconds, at the time.
private func read(
    at seconds: Int, _ modules: [(pid: pid_t, memory: Double, cpu: Double)]
) -> TableRead {
    let app = tableRead(at: seconds, app: (300, 0)).processes.values
    let extra = modules.map {
        ProcessSample(
            pid: $0.pid, parent: appPID, footprint: mb($0.memory), cpuTime: .seconds($0.cpu))
    }
    return TableRead(at: .seconds(seconds), Array(app) + extra)
}

private let ideas = ModuleProcess(pid: 50, module: "ideas", name: "Ideas", kind: .host)
private let notes = ModuleProcess(pid: 51, module: "notes", name: "Notes", kind: .host)
private let notesJob = ModuleProcess(pid: 60, module: "notes", name: "Notes", kind: .job)
private let gone = ModuleProcess(pid: 70, module: "gone", name: "Gone", kind: .host)

@Suite("performance module samples")
struct ModuleSamplesTests {
    // The largest is the largest host, as a job's CLI isn't the module itself, and a process that
    // ended before the read counts for nothing.
    @Test func theGroupHasItsCountMemoryAndLargest() throws {
        let modules = [ideas, notes, notesJob, gone]
        var history = SampleHistory()
        history.add(
            read(at: 0, [(50, 100, 1), (51, 180, 2), (60, 300, 0)]), app: appPID, terminals: [],
            modules: modules)
        history.add(
            read(at: 15, [(50, 120, 1.3), (51, 200, 2.6), (60, 320, 1.5)]), app: appPID,
            terminals: [], modules: modules)
        let use = try #require(history.newest?.use)
        expectEqual(use.modules.memory, mb(640))
        // 0.3 s, 0.6 s and 1.5 s of CPU in 15 s.
        #expect(abs(use.modules.cpu - 16) < 0.000_001)
        expectEqual(use.moduleCount, 2)
        expectEqual(use.jobCount, 1)
        expectEqual(use.largestModule, ModuleProcessUse(name: "Notes", memory: mb(200)))
        #expect(use.showsModules)
    }

    // A module host at 2 GB and three cores leaves Bifrost's total, its OK text and its checks as
    // they'd be without it (user decision, 2026-12-16).
    @Test func modulesStayOutOfBifrostsTotalAndChecks() throws {
        var history = SampleHistory()
        for at in stride(from: 0, through: 135, by: 15) {
            history.add(
                read(at: at, [(50, 2048, Double(at) * 3)]), app: appPID, terminals: [],
                modules: [ideas])
        }
        let use = try #require(history.newest?.use)
        expectEqual(use.modules, Use(memory: mb(2048), cpu: 300))
        expectEqual(use.total, use.app + use.terminals)
        expectEqual(HealthText.ok(use.total), "Bifrost is using 300 MB RAM and 0% CPU.")
        let input = HealthInput(
            now: .seconds(135), wall: wall(2026, 12, 16, 9, 0), history: history)
        let reasons = HealthChecks.reasons(input, zone: utc)
        #expect(reasons.isEmpty)
        expectEqual(HealthChecks.level(of: reasons, measured: input.hasFreshSample), .ok)
    }
}
