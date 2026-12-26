import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The core's services as a module's router reaches them, in HeimdallCoreTests' suite. Each test
// turns a permission off in the very turn the router hands its call to the service, after every
// check the router makes, so only the grant the service reads through the module its policy's
// calling gives it, as the service acts, can stop it.

// The run's switch as the router asks it. It stays on, and the second ask turns the permission off,
// as the router asks once as a call comes in and again in the turn it serves it.
@MainActor
private final class RunSwitch {
    private var asked = 0
    var onSecondAsk: () -> Void = {}

    func ask() -> Bool {
        asked += 1
        if asked == 2 { onSecondAsk() }
        return true
    }
}

// A core of its own on a test folder, with the fake links HeimdallCoreTests uses.
@MainActor
private struct ServicesRig {
    let folder: TemporaryFolder
    let links = LinkCalls()
    let core: HeimdallCore

    init() throws {
        let folder = try TemporaryFolder()
        self.folder = folder
        core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: links.links, clock: ManualClock(), log: { _ in })
        core.lists.developerOn = true
    }

    // Stops the core, then takes the folder away once its stores have saved, as a quit waits.
    func remove() {
        core.stopAll()
        let core = core
        folder.remove { await core.waitForWrites() }
    }

    func module(asks: [ModulePermission]) -> ModuleEntry {
        let manifest = ModuleManifest(
            id: "demo", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") })
        return DevModule(manifest: manifest, folder: folder.appending("demo"), sha256: "").entry
    }

    // Allows the module as the user would, and gives a router for a run of it whose second ask
    // of the switch turns permission off.
    func router(for module: ModuleEntry, losing permission: ModulePermission) async throws
        -> any CallRouter
    {
        let core = core
        core.lists.list(module)
        let approval = Task { await core.approve(module, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))
        #expect(core.granted(permission, to: module))
        let run = RunSwitch()
        run.onSecondAsk = { _ = core.setPermission(permission, on: false, module: module.id) }
        return core.router(for: module, isOn: { run.ask() })
    }
}

extension HeimdallCoreTests {
    // A notification whose grant goes as it's served is not-allowed, and nothing is sent, not even
    // a look at whether Notifications are on.
    @Test func aNotifyCallThatLosesItsGrantAsItsServedSendsNothing() async throws {
        let rig = try ServicesRig()
        defer { rig.remove() }
        let demo = rig.module(asks: [.notify])
        let router = try await rig.router(for: demo, losing: .notify)
        let answer = await router.answer(name: "notify", args: .object(["title": .string("Hi")]))
        expectEqual(answer, CallRefusal.notAllowed.outcome)
        #expect(!rig.core.granted(.notify, to: demo))
        #expect(rig.links.notes.isEmpty)
        #expect(!rig.links.seen.values.contains("notificationsOn"))
    }

    // A data call whose grant goes as it's served is not-allowed rather than an empty answer, which
    // would read as having no sessions, and Bifrost's data isn't read.
    @Test func aDataCallThatLosesItsGrantAsItsServedIsNotAllowed() async throws {
        // Each call, the permission it loses and the link it would read.
        let calls: [(String, ModulePermission, String)] = [
            ("sessions.list", .readSessions, "sessions"), ("usage.get", .readUsage, "usage"),
            ("serviceStatus.get", .readServiceStatus, "serviceStatus"),
        ]
        for (name, permission, link) in calls {
            let rig = try ServicesRig()
            defer { rig.remove() }
            rig.links.rows = [
                SessionSummary(
                    id: "row-a", shortId: nil, name: "Notes", state: .idle,
                    folder: "/Users/example/notes", branch: nil, lastActivity: 1)
            ]
            let demo = rig.module(asks: [permission])
            let router = try await rig.router(for: demo, losing: permission)
            let answer = await router.answer(name: name, args: .object([:]))
            expectEqual(answer, CallRefusal.notAllowed.outcome, "\(name)")
            #expect(!rig.core.granted(permission, to: demo), "\(name)")
            #expect(!rig.links.seen.values.contains(link), "\(name)")
        }
    }

    // A job whose grant goes as it's served is not-allowed, as it always has been, and starts
    // nothing, so the CLI isn't even looked for and nothing counts against the day's cap.
    @Test func aJobThatLosesItsGrantAsItsServedIsNotAllowed() async throws {
        let rig = try ServicesRig()
        defer { rig.remove() }
        let demo = rig.module(asks: [.jobs])
        let router = try await rig.router(for: demo, losing: .jobs)
        let args = WireValue.object(["prompt": .string("Sum up my notes.")])
        await expectEqual(
            router.answer(name: "llm.job", args: args), CallRefusal.notAllowed.outcome)
        #expect(!rig.core.granted(.jobs, to: demo))
        #expect(!rig.links.seen.values.contains("claude"))
        expectEqual(rig.core.record(demo.id).jobsToday, 0)
    }

    // A Discuss request whose grant goes as it's served is not-allowed, as it always has been,
    // and nothing reaches the desk, so Heimdall's panel doesn't even open.
    @Test func aDiscussThatLosesItsGrantAsItsServedIsNotAllowed() async throws {
        let rig = try ServicesRig()
        defer { rig.remove() }
        let demo = rig.module(asks: [.discuss])
        let router = try await rig.router(for: demo, losing: .discuss)
        let opened = rig.links.seen.values.count { $0 == "openHeimdall" }
        let args = WireValue.object(["title": .string("Look")])
        let answer = await router.answer(name: "discuss.request", args: args)
        expectEqual(answer, CallRefusal.notAllowed.outcome)
        #expect(!rig.core.granted(.discuss, to: demo))
        #expect(rig.core.desk.current == nil)
        expectEqual(rig.links.seen.values.count { $0 == "openHeimdall" }, opened)
    }

    // A Slack read whose grant goes as it's served is not-allowed, as it always has been, rather
    // than slack-not-connected, which a core with no Slack would give a module that still held
    // slack-read.
    @Test func aSlackReadThatLosesItsGrantAsItsServedIsNotAllowed() async throws {
        let rig = try ServicesRig()
        defer { rig.remove() }
        let demo = rig.module(asks: [.slackRead])
        let router = try await rig.router(for: demo, losing: .slackRead)
        rig.core.setChannels(["C0123ABCD"], module: demo.id)
        let args = WireValue.object(["channel": .string("C0123ABCD")])
        let answer = await router.answer(name: "slack.history", args: args)
        expectEqual(answer, CallRefusal.notAllowed.outcome)
        #expect(!rig.core.granted(.slackRead, to: demo))
    }
}
