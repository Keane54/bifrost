import BifrostModuleHostCore
import BifrostTestSupport
import Testing

@testable import Heimdall

// Notify's own service over the fake links HeimdallCoreTests uses, which write down each
// notification and every link the service used, and its samples over a log that writes down each
// line. Each call goes through notify's generated serve with the module as the router hands it
// over, whose switches a test can turn off while the call waits.

// The run's switch and the module's notify switch in Settings.
@MainActor
private final class Switches {
    var isOn = true
    var notify = true
}

// The module as the router hands it over: on while the run's switch is, and holding notify while
// both switches are on, as the core's policy reads the grant.
@MainActor
private func ideas(_ switches: Switches = Switches()) -> CallingModule {
    let manifest = ModuleManifest(
        id: "ideas", name: "Ideas", framework: 1,
        panels: [ModulePanel(id: "main", title: "Ideas")],
        permissions: [PermissionRequest(permission: .notify, reason: "To say when it's done.")])
    let entry = ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
    return CallingModule(
        entry: entry, isOn: { switches.isOn },
        allows: { switches.isOn && switches.notify && $0 == .notify })
}

@MainActor
private func notify(
    _ title: String, _ body: String = "", with service: any NotifyCalls,
    for module: CallingModule
) async -> Result<WireValue, CallRefusal> {
    await NotifyCall.notify(title: title, body: body).serve(with: service, for: module)
}

@MainActor
@Suite("Notify service", .testTimeLimit, .waitsForCleanup)
struct NotifyServiceTests {
    @Test func aNotificationGoesOutWithTheModulesName() async {
        let links = LinkCalls()
        let service = NotifyService(links: links.links)
        let answer = await notify("Hello", "Two new\nideas", with: service, for: ideas())
        expectEqual(answer, .success(.null))
        expectEqual(links.notes, [["ideas", "Ideas: Hello", "Two new\nideas"]])
    }

    // With Notifications off in Settings the module still gets null, so it can't tell they're
    // off, and nothing goes to the notifier.
    @Test func notificationsOffSendsNothingAndAnswersNull() async {
        let links = LinkCalls()
        links.notificationsOn = false
        let service = NotifyService(links: links.links)
        await expectEqual(notify("Hello", with: service, for: ideas()), .success(.null))
        #expect(links.notes.isEmpty)
        expectEqual(links.seen.values, ["notificationsOn"])
    }

    // A call that waits its turn on the main actor while the user turns notify off, or while the
    // module goes off, gets null as it does today, and the service doesn't even ask whether
    // Notifications are on.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async {
        let links = LinkCalls()
        let service = NotifyService(links: links.links)
        let (revoked, stopped) = (Switches(), Switches())
        let (unallowed, off) = (ideas(revoked), ideas(stopped))
        let first = Task { await notify("Hello", with: service, for: unallowed) }
        let second = Task { await notify("Hello", with: service, for: off) }
        revoked.notify = false
        stopped.isOn = false

        await expectEqual(ended(first), .success(.null))
        await expectEqual(ended(second), .success(.null))
        #expect(links.notes.isEmpty)
        #expect(links.seen.values.isEmpty)
    }

    // In sample mode a notification only writes its line to the Event log, and the module gets
    // null.
    @Test func aSampleNotificationOnlyLogs() async {
        let log = Recorder<String>()
        let samples = NotifySamples(log: { log.record($0) })
        await expectEqual(notify("Hello", "Body", with: samples, for: ideas()), .success(.null))
        expectEqual(log.values, ["Sample data: a notification, Hello"])
    }

    // MARK: Through the core

    @Test(.tags(.realProcess)) func notifyGoesOutWithTheModulesName() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let args: [String: WireValue] = ["title": .string("Hello"), "body": .string("Done.")]
        await expectEqual(rig.call(router, "notify", args), .value(.null))
        expectEqual(rig.links.notes, [["demo", "Demo: Hello", "Done."]])
        rig.links.notificationsOn = false
        await expectEqual(rig.call(router, "notify", args), .value(.null))
        expectEqual(rig.links.notes.count, 1)
    }
}
