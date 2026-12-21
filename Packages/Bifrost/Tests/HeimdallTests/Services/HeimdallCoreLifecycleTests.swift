import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The core telling its capability services about each module's life, in HeimdallCoreTests' suite.
// It's a file of its own so the suite's own file stays as it was until its step 8 part.

// A service that only writes down what it hears, in order.
@MainActor
private final class HearingService: CapabilityService {
    private(set) var heard: [String] = []

    func runEnded(module: String) { heard.append("runEnded \(module)") }

    func revoked(_ permission: ModulePermission, module: String) {
        heard.append("revoked \(permission.rawValue) \(module)")
    }

    func forget(module: String) async { heard.append("forget \(module)") }

    func stopAll() { heard.append("stopAll") }

    func flush() async { heard.append("flush") }
}

extension HeimdallCoreTests {
    // A run's end, a switch turned off, a Remove and a quit each reach every service, in
    // core.json's order. A Remove ends the run in the same turn and forgets in its task, and the
    // quit stops each service before waitForWrites flushes it.
    @Test func eachServiceHearsEachLifecycleEvent() async throws {
        let folder = try TemporaryFolder()
        let core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: LinkCalls().links, clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let hearing = HearingService()
        core.lifecycle.append(hearing)
        #expect(
            core.lifecycle.map { ObjectIdentifier($0) }
                == [
                    ObjectIdentifier(core.storageService), ObjectIdentifier(core.notifyService),
                    ObjectIdentifier(core.bifrostDataService),
                    ObjectIdentifier(core.jobsService), ObjectIdentifier(core.discussService),
                    ObjectIdentifier(core.slackService), ObjectIdentifier(core.linksService),
                    ObjectIdentifier(hearing),
                ])

        core.runEnded("demo")
        core.setPermission(.notify, on: false, module: "demo")
        let forget = core.startForget("demo")
        #expect(hearing.heard == ["runEnded demo", "revoked notify demo", "runEnded demo"])
        await ended(forget)
        core.stopAll()
        await core.waitForWrites()
        #expect(
            hearing.heard == [
                "runEnded demo", "revoked notify demo", "runEnded demo", "forget demo", "stopAll",
                "flush",
            ])
    }
}
