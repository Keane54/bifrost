import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The module processes the hub hands the Performance panel: each running host with its module,
// and the CLI of each running module job, on HubRig's fake host and its sleeping fake CLI. The
// panel reads the list on every tick, so a process leaves it as soon as it's gone.

private let ideasPanel = PanelID.module(id: "ideas", panel: "main")
private let notesPanel = PanelID.module(id: "notes", panel: "main")

@MainActor
@Suite("Module hub processes", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubProcessesTests {
    init() throws { try TestSandbox.require() }

    @Test func eachRunningHostIsListedWithItsModule() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(
            await hub.dev.load(folder: try rig.moduleFolder("notes", id: "notes", code: "draw()"))
                == nil)
        #expect(hub.moduleProcesses().isEmpty)
        hub.panelOpened(ideasPanel)
        hub.panelOpened(notesPanel)
        #expect(await waitUntil { rig.pids.count == 2 && hub.moduleProcesses().count == 2 })
        let listed = hub.moduleProcesses()
        expectEqual(Set(listed.map(\.pid)), Set(rig.pids))
        expectEqual(listed.map(\.module), ["ideas", "notes"])
        #expect(listed.allSatisfy { $0.name == "Ideas" && $0.kind == .host })
        // A module whose last panel closed has no host any more.
        hub.panelClosed(notesPanel)
        expectEqual(hub.moduleProcesses().map(\.module), ["ideas"])
    }

    // The job's CLI is listed from its start, under the module's name, and leaves the list as its
    // run ends.
    @Test func aRunningJobListsItsCLI() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, sleepingCLI: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.jobs, .jobsAuto], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(ideasPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let host = try #require(rig.pids.first)
        let jobs = core.jobsService.queue
        let request = JobRequest(prompt: "Sum up", input: "", json: false)
        let job = Task { await jobs.submit(request, module: "ideas") }
        #expect(await waitUntil { rig.claude.pid != nil })
        let cli = try #require(rig.claude.pid)
        #expect(
            await waitUntil {
                hub.moduleProcesses() == [
                    ModuleProcess(pid: host, module: "ideas", name: "Ideas", kind: .host),
                    ModuleProcess(pid: cli, module: "ideas", name: "Ideas", kind: .job),
                ]
            })
        expectEqual(
            core.jobsService.processes(),
            [
                ModuleProcess(pid: cli, module: "ideas", name: "ideas", kind: .job)
            ])

        hub.panelClosed(ideasPanel)
        await expectEqual(ended(job), .failure(.jobCancelled))
        #expect(await waitUntil { core.jobsService.processes().isEmpty })
        #expect(hub.moduleProcesses().isEmpty)
    }
}
