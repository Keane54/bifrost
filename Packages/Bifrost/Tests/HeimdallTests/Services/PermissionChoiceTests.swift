import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What an Allow writes once the user has used an approval's switches, and what each service hears
// when a module loses a permission, by a switch or because a version dropped it.

private let usageEntry = PermissionCase.entry("read-usage", PermissionCase.optional)
private let sessionsEntry = PermissionCase.entry("read-sessions", PermissionCase.optional)

@MainActor
@Suite("Permission choices", .testTimeLimit, .waitsForCleanup)
struct PermissionChoiceTests {
    private func demo(_ version: String, _ entries: [String]) throws -> PreparedInstall {
        let bytes = moduleBytes(version, entries: entries)
        let files = try ModuleFolder.check(
            manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: .current
        ).get()
        return PreparedInstall(
            files: files, source: try exampleSource(), tag: "v\(version)", commit: releaseCommit,
            repoID: releaseRepoID, notes: "")
    }

    // Answers the approval that shows with Allow and this choice, and gives the approval.
    private func allow(_ rig: InstallRig, _ choice: PermissionChoice = PermissionChoice())
        async throws -> ApprovalRequest
    {
        let approval = try #require(await rig.approval())
        rig.core.desk.answer(true, choice: choice, item: try #require(rig.core.desk.current).id)
        return approval
    }

    // One that's off at an install is remembered as refused, an update that asks for more leaves
    // it that way unless its switch is turned on, and one the module can't do without can't be
    // declined at all.
    @Test func aChoiceIsRememberedAcrossVersions() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let notify = PermissionCase.entry("notify")
        let install = rig.installing(try demo("1.2.0", [notify, usageEntry]))
        var approval = try await allow(rig, PermissionChoice(declined: [.readUsage, .notify]))
        #expect(approval.switches == [.readUsage] && approval.refused.isEmpty)
        #expect(await ended(install) == nil)
        var grants = rig.core.record("demo").grants
        #expect(grants.allowed == [.notify] && grants.removed == [.readUsage])

        for (version, more, choice) in [
            ("1.3.0", ["discuss"], PermissionChoice()),
            ("1.4.0", ["discuss", "open-links"], PermissionChoice(restored: [.readUsage])),
        ] {
            let entries = [notify, usageEntry] + more.map { PermissionCase.entry($0) }
            try scriptRelease(
                rig.host, tag: "v\(version)", files: moduleBytes(version, entries: entries))
            let update = rig.updating()
            approval = try await allow(rig, choice)
            expectEqual(approval.refused, [.readUsage])
            #expect(await ended(update) == nil)
            grants = rig.core.record("demo").grants
            let restored = !choice.restored.isEmpty
            expectEqual(grants.removed, (restored ? [] : [.readUsage]), "\(version)")
            expectEqual(grants.allowed.contains(.readUsage), restored, "\(version)")
            #expect(grants.allowed.contains(.discuss))
        }
        await rig.installed.waitForWrites()
        await expectEqual(rig.savedGrants("demo"), [.notify, .readUsage, .discuss, .openLinks])
    }

    // Turning one the module holds off in an update's approval takes it away as the switch in
    // Settings does, and each service hears so once.
    @Test func decliningOneItHoldsTakesItAway() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let hearing = HearingService()
        rig.core.listener = hearing
        let install = rig.installing(try demo("1.2.0", [usageEntry]))
        _ = try await allow(rig)
        #expect(await ended(install) == nil)
        expectEqual(rig.core.record("demo").grants.allowed, [.readUsage])
        let next = moduleBytes("1.3.0", entries: [usageEntry, sessionsEntry])
        try scriptRelease(rig.host, tag: "v1.3.0", files: next)
        let update = rig.updating()
        _ = try await allow(rig, PermissionChoice(declined: [.readUsage]))
        #expect(await ended(update) == nil)
        let grants = rig.core.record("demo").grants
        #expect(grants.allowed == [.readSessions] && grants.removed == [.readUsage])
        expectEqual(hearing.heard.filter { $0.hasPrefix("revoked") }, ["revoked read-usage demo"])
    }

    // It's taken away as the user answers, so it holds when the update or the Go back never goes
    // in, and the version that stays runs without it. Each asks as the version it's for wants
    // read-sessions too.
    @Test(arguments: [false, true])
    func decliningOneItHoldsStandsWhenTheVersionCantBeSaved(goingBack: Bool) async throws {
        let saves = FailingSaves()
        saves.letThrough()
        let rig = try InstallRig(steps: saves.steps)
        defer { rig.remove() }
        let (few, more) = ([usageEntry], [usageEntry, sessionsEntry])
        let install = rig.installing(try demo("1.2.0", goingBack ? more : few))
        _ = try await allow(rig)
        #expect(await ended(install) == nil)
        let next = moduleBytes("1.3.0", entries: goingBack ? few : more)
        try scriptRelease(rig.host, tag: "v1.3.0", files: next)
        if goingBack { #expect(await rig.answering(rig.updating()) == nil) }
        let version = rig.demo?.current.version.text
        expectEqual(version, (goingBack ? "1.3.0" : "1.2.0"))
        expectEqual(rig.core.record("demo").grants.allowed, [.readUsage])
        await rig.core.waitForWrites()

        saves.failAgain()
        let change = goingBack ? rig.goingBack() : rig.updating()
        let approval = try await allow(rig, PermissionChoice(declined: [.readUsage]))
        #expect(approval.switches.contains(.readUsage))
        await expectEqual(ended(change), .couldntSave)
        expectEqual(rig.demo?.current.version.text, version)
        let grants = rig.core.record("demo").grants
        #expect(grants.allowed.isEmpty && grants.removed == [.readUsage])
        await rig.core.waitForWrites()
        #expect(await rig.savedGrants("demo").isEmpty)
    }

    // A version that no longer asks for a permission takes it away in the same way, whichever it
    // is: each service hears once, and what the module had on the desk for it goes.
    @Test(arguments: ModulePermission.allCases)
    func anUpdateThatDropsAPermissionTellsItsService(_ permission: ModulePermission) async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let core = rig.core
        await core.waitForOpen()
        let entry = { (asks: [ModulePermission]) throws in
            let manifest = try ModuleManifest.parse(moduleBytes(asks: asks).manifest).get()
            return DevModule(manifest: manifest, folder: "/tmp/demo", sha256: "").entry
        }
        // llm-jobs-auto can't be asked for without llm-jobs, so it goes with it.
        let dropped: Set<ModulePermission> =
            permission == .jobs ? [.jobs, .jobsAuto] : [permission]
        let all = try entry(ModulePermission.allCases)
        core.lists.list(all)
        core.allow(all)
        // The picker an Allow of slack-read puts up, which only a lost slack-read takes away.
        expectEqual(core.desk.held, 1)
        let hearing = HearingService()
        core.listener = hearing
        core.allow(try entry(ModulePermission.allCases.filter { !dropped.contains($0) }))
        expectEqual(
            hearing.heard, dropped.sorted().map { "revoked \($0.rawValue) demo" })
        expectEqual(core.desk.held, (permission == .slackRead ? 0 : 1))
        #expect(core.record("demo").grants.allowed.isDisjoint(with: dropped))
        #expect(core.record("demo").grants.removed.isEmpty)
    }

    // A module's own Discuss request goes as it loses discuss, however it loses it.
    @Test(arguments: [true, false])
    func aLostDiscussTakesItsRequestOffTheDesk(bySwitch: Bool) async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let core = rig.core
        await core.waitForOpen()
        let entry = { (asks: [ModulePermission]) throws in
            let manifest = try ModuleManifest.parse(moduleBytes(asks: asks).manifest).get()
            return DevModule(manifest: manifest, folder: "/tmp/demo", sha256: "").entry
        }
        core.allow(try entry([.notify, .discuss]))
        let request = try #require(
            DiscussRequest.parse(
                title: .string("Tidy up"),
                cards: .array([
                    .object(["label": .string("The idea"), "text": .string("Tidy the list.")])
                ]), limits: .standard))
        let ask = DiscussAsk(
            module: "demo", moduleName: "Demo", source: "/tmp/demo", request: request)
        guard case .success = core.desk.discuss(ask) else {
            Issue.record("The desk refused the request")
            return
        }
        if bySwitch {
            core.setPermission(.discuss, on: false, module: "demo")
        } else {
            core.allow(try entry([.notify]))
        }
        #expect(core.desk.current == nil)
    }
}
