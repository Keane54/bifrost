// The processes Bifrost runs for modules in the Performance monitor: their own group, never a
// session's (docs/behaviour/health.md, "Performance"). Safety: the process table is a fake, so
// no test reads the real processes.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostHealth

// A process of a fake table: its memory in MB and its CPU time in seconds.
private func process(
    _ pid: pid_t, parent: pid_t, memory: Double, cpu: Double = 0
) -> ProcessSample {
    ProcessSample(pid: pid, parent: parent, footprint: mb(memory), cpuTime: .seconds(cpu))
}

private struct FakeTable: ProcessSampling {
    let table: [ProcessSample]

    func read() async -> [ProcessSample] { table }
}

private let host = ModuleProcess(pid: 50, module: "ideas", name: "Ideas", kind: .host)
private let job = ModuleProcess(pid: 60, module: "ideas", name: "Ideas", kind: .job)

@Suite("performance app usage of modules")
struct AppUsageModulesTests {
    // The job's CLI is a claude run, which the registry can list as a session of its own, and a
    // hook it started is its child. Both stay out of the sessions and count in the module group,
    // the hook with its job, as a session counts everything under it.
    @MainActor
    @Test func aModuleProcessCountsInItsOwnGroupNotASessions() async throws {
        let table = [
            process(appPID, parent: 1, memory: 400, cpu: 1),
            process(50, parent: appPID, memory: 120, cpu: 3),
            process(60, parent: appPID, memory: 250, cpu: 5),
            process(61, parent: 60, memory: 30, cpu: 1),
            process(100, parent: 1, memory: 300),
        ]
        let rows = [
            SessionRow.test(sessionId: "alpha-id", name: "alpha", pid: 100),
            SessionRow.test(sessionId: "job-id", name: "job", pid: 60),
        ]
        let usage = AppUsage(
            processes: FakeTable(table: table), app: appPID, terminals: { [] }, rows: { rows },
            chatPanels: { [] }, modules: { [host, job] })
        let earlier = TableRead(
            at: .seconds(5),
            [
                process(appPID, parent: 1, memory: 400, cpu: 1),
                process(50, parent: appPID, memory: 120, cpu: 2),
                process(60, parent: appPID, memory: 250, cpu: 4),
                process(61, parent: 60, memory: 30, cpu: 0.5),
            ])
        let reading = await usage.read(at: .seconds(15), since: earlier)
        expectEqual(reading.modules, [host, job])
        let sessions = try #require(reading.sessions)
        expectEqual(sessions.top.map(\.row.name), ["alpha"])
        expectEqual(sessions.total.memory, mb(300))

        var history = SampleHistory()
        history.add(earlier, app: appPID, terminals: [], modules: [host, job])
        history.add(reading.table, app: appPID, terminals: [], modules: reading.modules)
        let use = try #require(history.newest?.use)
        expectEqual(use.modules.memory, mb(400))
        // 1 s of the host, 1 s of the job and 0.5 s of its hook in 10 s.
        #expect(abs(use.modules.cpu - 25) < 0.000_001)
        expectEqual(use.moduleCount, 1)
        expectEqual(use.jobCount, 1)
        expectEqual(use.largestModule, ModuleProcessUse(name: "Ideas", memory: mb(120)))
    }
}
