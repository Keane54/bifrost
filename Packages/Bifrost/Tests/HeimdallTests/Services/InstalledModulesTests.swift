import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// Installing modules: the real installed store and version folders in the test's own support
// folder, a fake code host, and a real Heimdall core on fake links, whose desk the tests answer
// as the user would. Two tests run a hub as well, for a dev module of the same id.
// InstalledUpdatesTests uses the rig and the helpers here too.

// Saves of installed.json that fail until a test lets them through, as a full or broken disk
// would.
final class FailingSaves: Sendable {
    private let failing = Mutex(true)

    func letThrough() { failing.withLock { $0 = false } }

    func failAgain() { failing.withLock { $0 = true } }

    var steps: WriteSteps {
        WriteSteps(
            sync: WriteSteps.system.sync,
            rename: { [self] from, to in
                if failing.withLock({ $0 }) { throw POSIXError(.EIO) }
                try WriteSteps.system.rename(from, to)
            })
    }
}

// InstalledModules on a core, with what it told the hub and the Event log, and the clock its
// update checks run on.
@MainActor
final class InstallRig {
    let support: URL
    let core: HeimdallCore
    let installed: InstalledModules
    let host: FakeCodeHost
    let log: Recorder<String>
    let clock: ManualClock
    private(set) var changes: [InstalledChange] = []
    // The folder and links of a rig that made its own core, which remove() takes away.
    private let owned: TemporaryFolder?
    private let links: LinkCalls?

    // A rig with a core of its own. prepare gets the support folder before installed.json
    // opens, so a test can put files there first.
    convenience init(
        steps: WriteSteps = .system, limits: InstallLimits = .standard,
        inventory: HostInventory = .current, prepare: (URL) throws -> Void = { _ in }
    ) throws {
        let folder = try TemporaryFolder()
        let links = LinkCalls()
        let support = folder.url.appending(path: "support", directoryHint: .isDirectory)
        do {
            try prepare(support)
        } catch {
            folder.remove()
            throw error
        }
        let core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: links.links, clock: ManualClock(), log: { _ in })
        self.init(
            support: support, core: core, steps: steps, limits: limits, inventory: inventory,
            owned: folder, links: links)
    }

    // A rig on a hub's core and support folder, which the hub's rig takes away.
    convenience init(on hub: HubRig) throws {
        self.init(
            support: HubRig.support(of: hub.folder), core: try hub.core, steps: .system,
            limits: .standard, inventory: .current, owned: nil, links: hub.links)
    }

    private init(
        support: URL, core: HeimdallCore, steps: WriteSteps, limits: InstallLimits,
        inventory: HostInventory, owned: TemporaryFolder?, links: LinkCalls?
    ) {
        self.support = support
        self.core = core
        self.owned = owned
        self.links = links
        let (host, log, clock) = (FakeCodeHost(), Recorder<String>(), ManualClock())
        self.host = host
        self.log = log
        links?.log = log
        self.clock = clock
        installed = InstalledModules(
            support: support,
            installer: ModuleInstaller(
                host: host, limits: limits, moduleLimits: .standard, inventory: inventory),
            core: core, limits: limits, clock: clock, log: { log.record($0) }, steps: steps)
        installed.changed = { [unowned self] in self.changes.append($0) }
    }

    // Stops the checks and the core, and once installed.json and the core's stores have saved, as
    // a quit waits for them, takes away the folder the rig owns. A rig on a hub's folder waits the
    // same way, ahead of the hub's rig, which takes that folder away.
    func remove() {
        installed.stopAll()
        core.stopAll()
        let (installed, owned) = (installed, owned)
        TestCleanup.afterTest {
            await installed.waitForWrites()
            owned?.remove()
        }
    }

    // A rig on the same support folder and core with another inventory and a fresh code host, as
    // the next launch of a Bifrost that implements more, or less, would make. This rig's checks
    // stop, and it still owns the folder, so it's the one a test removes.
    func relaunched(inventory: HostInventory) -> InstallRig {
        installed.stopAll()
        return InstallRig(
            support: support, core: core, steps: .system, limits: .standard, inventory: inventory,
            owned: nil, links: links)
    }

    // Saves a dev module with the install's manifest, as a Load of it would.
    func saveDevModule(_ prepared: PreparedInstall) async {
        let store = await DevModuleStore.open(folder: support)
        let module = DevModule(manifest: prepared.files.manifest, folder: "/tmp/dev", sha256: "")
        await store.replace([module]).value
        core.lists.devStore = store
    }

    // Starts the install, which waits for the user's answer.
    func installing(_ prepared: PreparedInstall) -> Task<InstallRefusal?, Never> {
        let installed = installed
        return Task { await installed.install(prepared) }
    }

    // The approval Heimdall's panel shows, once it shows.
    func approval() async -> ApprovalRequest? {
        guard await waitUntil({ core.desk.current != nil }),
            case .approval(let approval)? = core.desk.current?.kind
        else { return nil }
        return approval
    }

    // Answers the approval that shows, as the user's click would.
    func answer(_ allow: Bool) -> Bool {
        guard let item = core.desk.current, case .approval = item.kind else { return false }
        core.desk.answer(allow, item: item.id)
        return true
    }

    // Installs the module, answering its approval.
    func install(_ prepared: PreparedInstall, allow: Bool = true) async -> InstallRefusal? {
        let install = installing(prepared)
        let end = TaskEnd(install)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        _ = answer(allow)
        return await ended(install)
    }

    // Everything under Modules/installed.
    var installedFolders: [String] {
        let root = InstallFolders.root(in: support).path(percentEncoded: false)
        return (FileManager.default.subpaths(atPath: root) ?? []).sorted()
    }

    // The modules a fresh open of installed.json finds.
    func saved() async -> [String] {
        await installed.waitForWrites()
        return await InstalledModuleStore.open(folder: support).modules.map(\.id)
    }

    // Starts waitForWrites as a quit does, and only comes back once the quit is waiting in it,
    // so a test that then lets a held save through knows the quit was there first.
    func quitting() async -> Task<Void, Never> {
        let started = TestSignal()
        let installed = installed
        let quit = Task {
            started.send()
            await installed.waitForWrites()
        }
        await started.wait(for: "the quit's start")
        return quit
    }

    // The permissions a fresh open of heimdall.json finds the module allowed, with nothing
    // waited for first.
    func savedGrants(_ id: String) async -> Set<ModulePermission> {
        await HeimdallStore.open(folder: support).record(id).grants.allowed
    }
}

// A module's two files, checked, as an install from a GitHub release or a folder has them. A
// GitHub install has the scripted repo's id unless a test gives none, as a module installed
// before Bifrost kept the id has.
func prepared(
    _ version: String = "1.2.0", id: String = "demo", asks: [ModulePermission] = [],
    source: InstallSource? = nil, repoID: Int? = releaseRepoID, requires: String? = nil,
    inventory: HostInventory = .current
) throws -> PreparedInstall {
    let bytes = moduleBytes(version, id: id, asks: asks, requires: requires)
    let files = try ModuleFolder.check(
        manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: inventory
    ).get()
    let source = try source ?? exampleSource()
    let fromGitHub = if case .github = source { true } else { false }
    return PreparedInstall(
        files: files, source: source, tag: fromGitHub ? "v\(version)" : nil,
        commit: fromGitHub ? releaseCommit : nil, repoID: fromGitHub ? repoID : nil,
        notes: fromGitHub ? "Fixes the due date." : "")
}

@MainActor
@Suite("Installed modules", .testTimeLimit, .waitsForCleanup)
struct InstalledModulesTests {
    // The approval names the version and source before anything's written, and on Install the
    // version folder goes in, the record names it with the tag's commit, the module gets what
    // the user allowed, and the hub and the Event log hear of it.
    @Test func anInstallAsksThenRecordsAndStages() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let demo = try prepared(asks: [.notify])
        let install = rig.installing(demo)
        let approval = try #require(await rig.approval())
        expectEqual(approval.kind, .install)
        #expect(approval.module == "demo" && approval.name == "Demo")
        expectEqual(approval.version, "1.2.0")
        #expect(approval.fromVersion == nil && approval.notes == nil)
        expectEqual(approval.source, "github.com/example-owner/demo-module")
        expectEqual(approval.permissions.map(\.permission), [.notify])
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        #expect(rig.answer(true))
        #expect(await ended(install) == nil)

        let module = try #require(rig.installed.modules.first)
        expectEqual(rig.installed.modules.count, 1)
        #expect(module.id == "demo" && module.manifest == demo.files.manifest)
        #expect(module.source == (try exampleSource()) && module.previous == nil)
        #expect(module.current.version.text == "1.2.0" && module.current.tag == "v1.2.0")
        expectEqual(module.current.commit, releaseCommit)
        expectEqual(module.current.manifestSha256, demo.files.manifestSha256)
        expectEqual(module.current.codeSha256, demo.files.codeSha256)
        expectEqual(module.tags, ["v1.2.0": releaseCommit])
        let folder = InstallFolders.path(id: "demo", folder: module.current.folder, in: rig.support)
        let manifestPath = "\(folder)/\(ModuleFolder.manifestName)"
        expectEqual(FileManager.default.contents(atPath: manifestPath), demo.files.manifestBytes)
        let codePath = "\(folder)/\(ModuleFolder.codeName)"
        expectEqual(FileManager.default.contents(atPath: codePath), demo.files.code)
        expectEqual(rig.changes, [.added("demo")])
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        expectEqual(
            rig.log.values, ["demo: Installed 1.2.0 from github.com/example-owner/demo-module."])
        await expectEqual(rig.saved(), ["demo"])
    }

    // Decision 2: an install shows even when the module asks for no permissions.
    @Test func anInstallAskingForNothingStillAsks() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let install = rig.installing(try prepared())
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .install && approval.permissions.isEmpty)
        #expect(rig.installed.modules.isEmpty)
        #expect(rig.answer(true))
        #expect(await ended(install) == nil)
        expectEqual(rig.installed.modules.map(\.id), ["demo"])
    }

    // A module whose requires this build can't meet is refused before Heimdall's panel asks
    // anything, from a folder or from a release, with nothing staged or recorded, and the Event log
    // says what it needs. A Bifrost that has it installs the same files.
    @Test func anInstallThisBuildCantRunIsRefusedBeforeItAsks() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let bytes = moduleBytes("1.2.0", requires: laterRequires)
        let folder = try installFolder("demo", in: parent, bytes: bytes)
        let refusal = await rig.installed.installFromFolder(folder)
        guard case .load(.needsNewerBifrost(let incompatibility))? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(refusal?.text, "Incompatible with this version of Bifrost.")
        let slack = UnmetRequirement(capability: "slack", needs: slackLater, has: slackNow)
        expectEqual(incompatibility.unmet, [slack])
        try scriptRelease(rig.host, tag: "v1.2.0", files: bytes)
        let fromRelease = await rig.installed.prepareFromRelease("example-owner/demo-module")
        expectEqual(fromRelease, .failure(.load(.needsNewerBifrost(incompatibility))))
        #expect(rig.core.desk.current == nil)
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        #expect(rig.changes.isEmpty)
        let line = "demo 1.2.0 incompatible. \(needsLaterSlack)"
        expectEqual(rig.log.values, [line, line])
        await expectEqual(rig.saved(), [])

        let later = rig.relaunched(inventory: laterInventory)
        let install = Task { await later.installed.installFromFolder(folder) }
        #expect(await later.answering(install) == nil)
        expectEqual(later.installed.modules.map(\.id), ["demo"])
    }

    @Test func dontInstallLeavesNothing() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        await expectEqual(rig.install(try prepared(asks: [.notify]), allow: false), .notAllowed)
        #expect(rig.installed.modules.isEmpty)
        #expect(rig.installedFolders.isEmpty)
        #expect(rig.changes.isEmpty && rig.log.values.isEmpty)
        expectEqual(rig.core.record("demo"), ModuleRecord())
        await expectEqual(rig.saved(), [])
    }

    // A second install of an installed id is refused before it asks, and so is one from the
    // same repo under another id, however the repo's name is cased, as GitHub ignores case.
    @Test func anIdAlreadyInstalledIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        await expectEqual(rig.installed.install(try prepared("1.3.0")), .alreadyInstalled("demo"))
        let shouting = InstallSource.github(
            try #require(GitHubRepo.parse("Example-Owner/DEMO-module")))
        let other = try prepared(id: "other", source: shouting)
        await expectEqual(rig.installed.install(other), .alreadyInstalled("demo"))
        #expect(rig.core.desk.current == nil)
        expectEqual(rig.installed.modules.map(\.current.version.text), ["1.2.0"])
        expectEqual(rig.changes, [.added("demo")])
    }

    // A dev module with the id keeps it: the install is refused before it asks, and the dev
    // module's grants stay.
    @Test func anIdLoadedAsADevModuleIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let demo = try prepared(asks: [.notify])
        await rig.core.waitForOpen()
        rig.core.allow(
            ModuleEntry(
                manifest: demo.files.manifest, folder: "", codeSha256: demo.files.codeSha256,
                manifestSha256: nil, origin: .dev))
        await rig.saveDevModule(demo)
        await expectEqual(rig.installed.install(demo), .load(.duplicate("demo")))
        #expect(rig.core.desk.current == nil)
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
    }

    // R22: a dev module saved while Developer mode is off isn't listed, but it still has its id.
    @Test func anIdSavedAsADevModuleIsRefusedWhileDeveloperModeIsOff() async throws {
        let hubRig = try HubRig()
        defer { hubRig.remove() }
        let hub = hubRig.hub
        let folder = try hubRig.moduleFolder("ideas-module", id: "ideas", code: "draw()")
        #expect(try await hubRig.loadAllowing(folder) == nil)
        hubRig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(hub.entry("ideas") == nil)
        let rig = try InstallRig(on: hubRig)
        let refusal = await rig.installed.install(try prepared(id: "ideas"))
        expectEqual(refusal, .load(.duplicate("ideas")))
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
    }

    // A record and storage for the id, from a Remove that didn't finish, are gone by the time
    // the approval shows, so the module asks for everything and starts empty.
    @Test func aLeftoverRecordIsForgottenFirst() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let demo = try prepared(asks: [.notify])
        await rig.core.waitForOpen()
        let leftover = ModuleEntry(
            manifest: demo.files.manifest, folder: "", codeSha256: demo.files.codeSha256,
            manifestSha256: nil, origin: .installed(demo.source))
        rig.core.allow(leftover)
        let router = rig.core.router(for: leftover, isOn: { true })
        let set = await router.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        await rig.core.waitForWrites()
        let data = try #require(ModuleStorage.folder(for: "demo", in: rig.support))
        #expect(fileExists(data.path(percentEncoded: false)))
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])

        let install = rig.installing(demo)
        let approval = try #require(await rig.approval())
        expectEqual(approval.new, [.notify])
        expectEqual(rig.core.record("demo"), ModuleRecord())
        #expect(!fileExists(data.path(percentEncoded: false)))
        #expect(rig.answer(false))
        await expectEqual(ended(install), .notAllowed)
    }

    // R19: the dev list has the same id by the time the install's approval is answered. A Load is
    // refused while the install runs (ModuleLists.claims), so the test does what a Load does: its
    // forget leaves the install's approval up, and once it's answered the install finds the id
    // taken, so it stages nothing and grants nothing.
    @Test func anInstallLosesToARemoveWhileItAsks() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let ideas = try prepared(id: "ideas", asks: [.notify])
        let install = rig.installing(ideas)
        let asked = try #require(await rig.approval())
        await rig.core.forget("ideas")
        await rig.saveDevModule(ideas)
        expectEqual(rig.core.desk.current?.kind, .approval(asked))
        #expect(rig.answer(true))
        await expectEqual(ended(install), .load(.duplicate("ideas")))
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        #expect(rig.changes.isEmpty && rig.log.values.isEmpty)
        #expect(!rig.core.record("ideas").grants.allowed.contains(.notify))
    }

    // A second install of the same module while the first asks is refused at once with the busy
    // text, and only the first's approval shows.
    @Test func oneOperationAtATimePerModule() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let first = rig.installing(try prepared("1.2.0"))
        _ = try #require(await rig.approval())
        let second = await rig.installed.install(try prepared("1.3.0"))
        expectEqual(second, .busy)
        expectEqual(
            second?.text, "Bifrost is already working on this module, try again when it's done.")
        expectEqual(rig.core.desk.held, 1)
        #expect(rig.answer(true))
        #expect(await ended(first) == nil)
        expectEqual(rig.installed.modules.map(\.current.version.text), ["1.2.0"])
    }

    // M3: an install whose record doesn't reach the disk stops there, and nothing of the module
    // counts as installed. Once saves work again, the same install goes in.
    @Test func anInstallWhoseRecordDoesntSaveLeavesNothingInstalled() async throws {
        let saves = FailingSaves()
        let rig = try InstallRig(steps: saves.steps)
        defer { rig.remove() }
        let demo = try prepared(asks: [.notify])
        await expectEqual(rig.install(demo), .couldntSave)
        #expect(rig.installed.modules.isEmpty)
        #expect(rig.changes.isEmpty && rig.log.values.isEmpty)
        #expect(rig.core.record("demo").grants.allowed.isEmpty)
        await expectEqual(rig.saved(), [])

        saves.letThrough()
        #expect(await rig.install(demo) == nil)
        expectEqual(rig.installed.modules.map(\.id), ["demo"])
        expectEqual(rig.changes, [.added("demo")])
        await expectEqual(rig.saved(), ["demo"])
    }

    // A Remove whose record doesn't save keeps the module with its grants and files, as the file
    // still names it. One that saves forgets the module and takes its folders away.
    @Test func aRemoveWhoseRecordDoesntSaveKeepsTheModule() async throws {
        let saves = FailingSaves()
        saves.letThrough()
        let rig = try InstallRig(steps: saves.steps)
        defer { rig.remove() }
        #expect(await rig.install(try prepared(asks: [.notify])) == nil)
        let folders = rig.installedFolders
        #expect(!folders.isEmpty)

        saves.failAgain()
        rig.installed.remove("demo")
        await rig.installed.waitForWrites()
        expectEqual(rig.installed.modules.map(\.id), ["demo"])
        expectEqual(rig.installedFolders, folders)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        expectEqual(rig.changes, [.added("demo")])

        saves.letThrough()
        rig.installed.remove("demo")
        await rig.installed.waitForWrites()
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        expectEqual(rig.core.record("demo"), ModuleRecord())
        expectEqual(rig.changes, [.added("demo"), .removed("demo")])
        await expectEqual(rig.saved(), [])
    }

    // I1: an installed.json from a later Bifrost is never saved over, and nor is a version 1
    // file whose modules isn't a list, so an install is refused before it asks, and nothing's
    // written: no version folder, no backup and no grant. The record and every folder are all
    // still there after the next open, where a save naming only the new module would have let
    // that open's tidy take them.
    @Test func anInstallBesideARecordItCantListWritesNothing() async throws {
        let texts = [
            #"{"modules":[{"id":"later-module"}],"version":2}"#,
            #"{"modules":{"later-module":{}},"version":1}"#,
        ]
        for text in texts {
            try await installWritesNothing(beside: text)
        }
    }

    private func installWritesNothing(beside text: String) async throws {
        let rig = try InstallRig(prepare: { support in
            let version = InstallFolders.root(in: support)
                .appending(path: "later-module/0123456789abcdef", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
            try Data("a later app's file".utf8).write(to: version.appending(path: "module.js"))
            try Data(text.utf8).write(to: InstalledModuleStore.file(in: support))
        })
        defer { rig.remove() }
        await rig.installed.waitForOpen()
        let folders = rig.installedFolders
        expectEqual(
            folders,
            [
                "later-module", "later-module/0123456789abcdef",
                "later-module/0123456789abcdef/module.js",
            ], "\(text)")
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("notes-module", in: parent, bytes: moduleBytes(id: "notes"))

        await expectEqual(rig.installed.install(try prepared(asks: [.notify])), .couldntSave)
        await expectEqual(rig.installed.installFromFolder(folder), .couldntSave)
        #expect(rig.core.desk.current == nil)
        #expect(rig.installed.modules.isEmpty && rig.installedFolders == folders)
        #expect(rig.changes.isEmpty && rig.log.values.isEmpty)
        #expect(rig.core.record("demo").grants.allowed.isEmpty)
        let file = InstalledModuleStore.file(in: rig.support)
        try expectEqual(Data(contentsOf: file), Data(text.utf8))
        let modules = file.deletingLastPathComponent().path(percentEncoded: false)
        let names = try FileManager.default.contentsOfDirectory(atPath: modules)
        #expect(!names.contains { $0.contains("backup") })
        await expectEqual(rig.saved(), [])
        expectEqual(rig.installedFolders, folders, "\(text)")
        try expectEqual(Data(contentsOf: file), Data(text.utf8))
    }

    // What the user typed is read as a repo first, and a release whose repo is already installed
    // is refused before the install dialog offers it.
    @Test func aReleaseIsPreparedFromWhatTheUserTyped() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let notARepo = await rig.installed.prepareFromRelease("example-owner")
        expectEqual(notARepo.map(\.tag), .failure(.release(.notARepo)))
        expectEqual(rig.host.calls, [])

        try scriptRelease(rig.host, files: moduleBytes())
        let ready = try await rig.installed.prepareFromRelease(
            " https://github.com/example-owner/demo-module/ "
        ).get()
        #expect(ready.source == (try exampleSource()) && ready.tag == "v1.2.0")
        #expect(await rig.install(ready) == nil)
        let asked = rig.host.calls
        let again = await rig.installed.prepareFromRelease("Example-Owner/demo-module")
        expectEqual(again.map(\.tag), .failure(.alreadyInstalled("demo")))
        // The installed repo is caught before GitHub hears anything.
        expectEqual(rig.host.calls, asked)
    }

    // M4: an install from a release reads the repo's numeric id after the release and before
    // anything's downloaded, and the record keeps it, on disk too. An id GitHub doesn't give
    // refuses the install there, with nothing downloaded or asked.
    @Test func anInstallRecordsTheRepoID() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let repo = try releaseRepo()
        try scriptRelease(rig.host, files: moduleBytes())
        rig.host.answer(repoID: .failure(.offline))
        let offline = await rig.installed.prepareFromRelease("example-owner/demo-module")
        expectEqual(offline.map(\.tag), .failure(.release(.offline)))
        expectEqual(rig.host.calls, [.latestRelease(repo), .repoID(repo)])

        rig.host.answer(repoID: .success(releaseRepoID))
        let ready = try await rig.installed.prepareFromRelease("example-owner/demo-module").get()
        expectEqual(ready.repoID, releaseRepoID)
        let limits = InstallLimits.standard
        expectEqual(
            Array(rig.host.calls.dropFirst(2)),
            [
                .latestRelease(repo), .repoID(repo),
                .download(assetID: 1, repo: repo, limit: limits.manifestBytes),
                .download(assetID: 2, repo: repo, limit: limits.codeBytes),
                .commit(tag: "v1.2.0", repo: repo),
            ])
        #expect(await rig.install(ready) == nil)
        expectEqual(rig.installed.modules.map(\.repoID), [releaseRepoID])
        await rig.installed.waitForWrites()
        let saved = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(saved.map(\.repoID), [releaseRepoID])
    }

    // A Remove while an install's record is still saving does nothing, as the file doesn't name
    // the module yet, so the install's save stands on its own and the module goes in whole.
    @Test func aRemoveWhileAnInstallSavesDoesNothing() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        let install = rig.installing(try prepared(asks: [.notify]))
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilWriting())
        rig.installed.remove("demo")
        #expect(rig.installed.modules.isEmpty)
        gate.openAll()
        #expect(await ended(install) == nil)
        expectEqual(rig.installed.modules.map(\.id), ["demo"])
        expectEqual(rig.changes, [.added("demo")])
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        #expect(!rig.installedFolders.isEmpty)
        await expectEqual(rig.saved(), ["demo"])
    }

    // 1C M1: a quit that comes while an install's record is saving waits for the grants that
    // follow it as well, so once the wait is over heimdall.json holds what the user allowed and
    // the module doesn't come back with its permissions off.
    @Test func aQuitWhileAnInstallSavesKeepsItsGrants() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        let install = rig.installing(try prepared(asks: [.notify]))
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilWriting())
        let quit = await rig.quitting()
        gate.openAll()
        await ended(quit)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        await expectEqual(rig.savedGrants("demo"), [.notify])
        #expect(await ended(install) == nil)
    }

    // 1C M1 once the record has landed: the seam holds the install after installed.json holds
    // the record and before the grants, and a quit that starts there has to wait for the
    // grants. The quit reads heimdall.json as it ends, so one that doesn't wait ends while the
    // seam still holds and reads nothing. It gets a second to do that, which is all a pass costs.
    @Test func aQuitAfterTheRecordLandsWaitsForItsGrants() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        rig.installed.recordSaved = { await gate.pass() }
        let install = rig.installing(try prepared(asks: [.notify]))
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilHolding())
        let (installed, quitEnded) = (rig.installed, TestSignal())
        let quit = Task {
            await installed.waitForWrites()
            let grants = await rig.savedGrants("demo")
            quitEnded.send()
            return grants
        }
        _ = await quitEnded.value(within: .seconds(1))
        gate.openAll()
        await expectEqual(ended(quit), [.notify])
        #expect(await ended(install) == nil)
    }

    // A Remove whose record is still saving keeps the id claimed until Heimdall has forgotten
    // the module, so a dev Load can't take the id in that window and lose what it's given to
    // the Remove's forget, or end up beside a module a failed save put back.
    @Test func aRemoveThatsStillSavingClaimsTheID() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        gate.open()
        #expect(await rig.install(try prepared()) == nil)
        rig.installed.remove("demo")
        #expect(await gate.waitUntilWriting())
        #expect(rig.installed.modules.isEmpty)
        #expect(rig.core.lists.claims("demo"))
        gate.openAll()
        await rig.installed.waitForWrites()
        #expect(!rig.core.lists.claims("demo"))
    }

    // The check after the copy: a dev module takes the id while the files are copied, so the
    // version folder that's just gone in goes again and the module gets nothing.
    @Test func anIdTakenWhileStagingTakesItsFolderAway() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let demo = try prepared(asks: [.notify])
        await rig.saveDevModule(demo)
        // The dev list has the module only from the end of the copy, so the checks before the
        // approval and after it both let the install go on.
        let dev = rig.core.lists.devStore
        rig.core.lists.devStore = nil
        let staged = Recorder<[String]>()
        rig.installed.filesStaged = {
            staged.record(rig.installedFolders)
            rig.core.lists.devStore = dev
        }
        await expectEqual(rig.install(demo), .load(.duplicate("demo")))
        #expect(staged.values.count == 1 && staged.values.first?.isEmpty == false)
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        #expect(rig.changes.isEmpty && rig.log.values.isEmpty)
        #expect(rig.core.record("demo").grants.allowed.isEmpty)
        await expectEqual(rig.saved(), [])
    }
}
