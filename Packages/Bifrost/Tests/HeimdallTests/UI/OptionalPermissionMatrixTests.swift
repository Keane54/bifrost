import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Every way a module comes in or starts, with a permission it needs or can do without, that this
// Bifrost knows or doesn't, and each answer the user may have given it before.

struct PermissionMatrixRow: Sendable, CustomTestStringConvertible {
    enum Way: String, Sendable, CaseIterable { case install, update, start, load, reload, goBack }
    enum Answer: String, Sendable, CaseIterable { case none, allowed, removed }

    let way: Way
    let optional: Bool
    let known: Bool
    let answer: Answer

    var testDescription: String {
        "\(way.rawValue), \(optional ? "optional" : "required"), "
            + "\(known ? "known" : "unknown"), answered \(answer.rawValue)"
    }

    static let all = Way.allCases.flatMap { way in
        [true, false].flatMap { optional in
            [true, false].flatMap { known in
                Answer.allCases.map {
                    PermissionMatrixRow(way: way, optional: optional, known: known, answer: $0)
                }
            }
        }
    }

    static func rows(_ way: Way) -> [PermissionMatrixRow] { all.filter { $0.way == way } }

    var id: String { known ? "notify" : laterPermission }
    var entry: String { PermissionCase.entry(id, optional ? PermissionCase.optional : "") }
    // heimdall.json's record of the module before.
    var record: String {
        let ids = { (answer: Answer) in answer == self.answer ? #"["\#(id)"]"# : "[]" }
        return #"{"grants":{"allowed":\#(ids(.allowed)),"removed":\#(ids(.removed))}}"#
    }

    // MARK: What has to happen

    // Only one the module can't do without that this build doesn't know stops it.
    var refused: Bool { !optional && !known }
    // An install and a Load start the id again from nothing, so an old answer doesn't count.
    private var before: Answer { way == .install || way == .load ? .none : answer }
    // The permissions the approval marks as unanswered, or nil when nothing's asked. An install
    // and an update always show, and an unknown one never does.
    var asked: Set<ModulePermission>? {
        if refused { return nil }
        let new: Set<ModulePermission> = known && before == .none ? [.notify] : []
        return new.isEmpty && way != .install && way != .update ? nil : new
    }
    // The answer after it, once the user has allowed what was asked.
    var after: Answer {
        if refused { return answer }
        return asked == [.notify] ? .allowed : before
    }
}

// Half the rows start a host, so each way in has a test that runs its rows one after another,
// rather than all of them starting one at once (PublicationWriterTests).
@MainActor
@Suite(
    "Optional permissions, every way in", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct OptionalPermissionMatrixTests {
    init() throws { try TestSandbox.require() }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.install))
    func anInstallTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await install(row)
    }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.update))
    func anUpdateTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await install(row)
    }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.goBack))
    func goingBackTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await install(row)
    }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.start))
    func aStartTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await hub(row)
    }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.load))
    func aLoadTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await hub(row)
    }

    @Test(.serialized, arguments: PermissionMatrixRow.rows(.reload))
    func aReloadTreatsThePermissionAsItShould(_ row: PermissionMatrixRow) async throws {
        try await hub(row)
    }

    // Each way in has a test of its own above, and each of them every combination of the rest.
    @Test func noRowIsLeftOut() {
        let ways: [PermissionMatrixRow.Way] = [.install, .update, .goBack, .start, .load, .reload]
        expectEqual(Set(ways), Set(PermissionMatrixRow.Way.allCases))
        // Needed or not, known or not, and the three answers.
        let combinations = ways.count * 2 * 2 * 3
        expectEqual(Set(PermissionMatrixRow.all.map(\.testDescription)).count, combinations)
    }

    // The answer heimdall.json holds for the permission.
    private func saved(_ row: PermissionMatrixRow, _ id: String, in support: URL) throws
        -> PermissionMatrixRow.Answer
    {
        let grants = try StoreText.record(id, in: support)?.object?["grants"]?.object
        let holds = { (key: String) in
            grants?[key]?.array?.contains(.string(row.id)) == true
        }
        return holds("allowed") ? .allowed : holds("removed") ? .removed : .none
    }

    // Presses Allow on the approval, when one shows, and gives what it marked as unanswered.
    private func allowing(_ task: TaskEnd, _ core: HeimdallCore) async
        -> Set<ModulePermission>?
    {
        #expect(await waitUntil { task.ended || core.desk.current != nil })
        guard let item = core.desk.current, case .approval(let approval) = item.kind else {
            return nil
        }
        #expect(!approval.permissions.contains { $0.permission != .notify })
        core.desk.answer(true, item: item.id)
        return approval.new
    }

    // MARK: Installed modules

    private func install(_ row: PermissionMatrixRow) async throws {
        // An earlier launch, of a Bifrost that knew whatever the module asks for, installed it.
        let first = try InstallRig()
        defer { first.remove() }
        if row.way != .install {
            let bytes = moduleBytes("1.2.0", entries: row.way == .goBack ? [row.entry] : [])
            let files = try ModuleFolder.check(
                manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: nil
            ).get()
            let prepared = PreparedInstall(
                files: files, source: try exampleSource(), tag: "v1.2.0", commit: releaseCommit,
                repoID: releaseRepoID, notes: "")
            #expect(await first.install(prepared) == nil)
        }
        if row.way == .goBack {
            try scriptRelease(first.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
            #expect(await first.answering(first.updating()) == nil)
        }
        await first.installed.waitForWrites()
        let rig = try InstallRig { support in
            if FileManager.default.fileExists(atPath: first.support.path(percentEncoded: false)) {
                try FileManager.default.copyItem(at: first.support, to: support)
            }
            try StoreText.writeGrants(["demo": row.record], in: support)
        }
        defer { rig.remove() }
        await rig.installed.waitForOpen()
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder(
            "demo", in: parent, bytes: moduleBytes("1.2.0", entries: [row.entry]))
        let release = moduleBytes("1.3.0", entries: [row.entry])
        try scriptRelease(rig.host, tag: "v1.3.0", files: release)
        let installed = rig.installed
        let work: Task<InstallRefusal?, Never> =
            switch row.way {
            case .install: Task { await installed.installFromFolder(folder) }
            case .update: rig.updating()
            case .goBack, .start, .load, .reload: rig.goingBack()
            }
        await expectEqual(allowing(TaskEnd(work), rig.core), row.asked)
        let refusal = await ended(work)
        expectEqual((refusal != nil), row.refused, "\(String(describing: refusal))")
        await rig.installed.waitForWrites()
        let version = rig.demo?.current.version.text
        switch row.way {
        case .install: expectEqual(version, (row.refused ? nil : "1.2.0"))
        case .update: expectEqual(version, (row.refused ? "1.2.0" : "1.3.0"))
        case .goBack, .start, .load, .reload:
            expectEqual(version, (row.refused ? "1.3.0" : "1.2.0"))
        }
        try expectEqual(saved(row, "demo", in: rig.support), row.after)
        expectEqual(
            rig.core.record("demo").grants.allowed,
            (row.known && row.after == .allowed
                ? [.notify] : []))
    }

    // MARK: The hub

    private func hub(_ row: PermissionMatrixRow) async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        let id = row.way == .start ? "demo" : "ideas"
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        switch row.way {
        case .start:
            let bytes = moduleBytes(entries: [row.entry])
            let files = try ModuleFolder.check(
                manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: nil
            ).get()
            let prepared = PreparedInstall(
                files: files, source: try exampleSource(), tag: "v1.2.0", commit: releaseCommit,
                repoID: releaseRepoID, notes: "")
            #expect(try await rig.install(prepared) == nil)
        case .reload: #expect(try await rig.loadAllowing(folder) == nil)
        case .load, .install, .update, .goBack: break
        }
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        try StoreText.writeGrants([id: row.record], in: support)
        try rig.writeManifest(id: "ideas", entries: [row.entry], in: folder)

        let next = rig.anotherHub(installs: true)
        defer { next.stopAll() }
        await next.waitForOpen()
        let core = try #require(next.core)
        await core.waitForOpen()
        if row.way != .start {
            let work = Task {
                row.way == .load
                ? await next.dev.load(folder: folder) : await next.dev.reload("ideas")
            }
            await expectEqual(allowing(TaskEnd(work), core), row.asked)
            let refusal = await ended(work)
            expectEqual(
                refusal, (row.refused ? .manifest(.unknownPermission(laterPermission)) : nil))
        }
        next.panelOpened(PanelID.module(id: id, panel: "main"))
        // A Reload that's refused leaves the build it had, which still runs. Any other refusal
        // starts nothing.
        if row.refused && row.way != .reload {
            #expect(!rig.fake.started)
        } else {
            #expect(await waitUntil { rig.pids.count == 1 })
        }
        if row.way == .start, row.asked != nil {
            #expect(await waitUntil { core.desk.current != nil })
            guard let item = core.desk.current, case .approval(let approval) = item.kind else {
                return
            }
            #expect(approval.new == row.asked && approval.kind == .askAgain)
            #expect(core.record(id).grants.allowed.isEmpty)
            core.desk.answer(true, item: item.id)
            #expect(await waitUntil { rig.pids.count == 2 })
        }
        #expect(core.desk.current == nil)
        next.stopAll()
        await next.waitForWrites()
        try expectEqual(saved(row, id, in: support), row.after)
        expectEqual(
            core.record(id).grants.allowed,
            (row.known && row.after == .allowed
                ? [.notify] : []))
    }
}
