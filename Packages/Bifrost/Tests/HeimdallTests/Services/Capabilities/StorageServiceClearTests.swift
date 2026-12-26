import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The storage service's side of the offer to clear a module's data: the check after a module
// loses slack-read, and the clear. It's a file of its own in StorageServiceTests' suite, as that
// file's rig is private to it. Nothing here is being forgotten, so isForgetting gives nothing.

@MainActor
private struct ClearRig {
    let support: TemporaryFolder
    let service: StorageService
    // Every offer the service hands the core, as "module permission".
    let offers = Recorder<String>()
    let log = Recorder<StoreEvent>()

    init() throws {
        support = try TemporaryFolder()
        service = StorageService(
            supportFolder: support.url, limits: .standard, clock: ManualClock(), log: log,
            isForgetting: { _ in nil })
        let offers = offers
        service.offer = { offers.record("\($0) \($1.rawValue)") }
    }

    func module(_ id: String = "ideas") -> CallingModule {
        let manifest = ModuleManifest(
            id: id, name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")], permissions: [])
        let entry = ModuleEntry(
            manifest: manifest, folder: support.appending(id), codeSha256: "",
            manifestSha256: nil, origin: .dev)
        return CallingModule(entry: entry, isOn: { true }, allows: { _ in true })
    }

    func folder(_ id: String = "ideas") throws -> String {
        try #require(ModuleStorage.folder(for: id, in: support.url)).path(percentEncoded: false)
    }

    func set(_ key: String, _ value: WireValue, in id: String = "ideas") async {
        let result = await service.set(key: key, value: value, for: module(id))
        if case .failure(let refusal) = result { Issue.record("The set was refused: \(refusal)") }
    }
}

extension StorageServiceTests {
    // With no storage open the check reads the file on disk and makes nothing, and with one open
    // it reads the values the module holds now, so a module that removed everything has nothing.
    @Test func hasDataReadsTheStorageOrTheDisk() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        #expect(!(await rig.service.hasData(module: "ideas")))
        #expect(!fileExists(try rig.folder()))
        #expect(!(await rig.service.hasData(module: "../ideas")))

        await rig.set("k", .number(1))
        #expect(await rig.service.hasData(module: "ideas"))
        await rig.set("k", .null)
        #expect(!(await rig.service.hasData(module: "ideas")))
        await rig.set("k", .number(2))
        await rig.service.flush()

        let next = StorageService(
            supportFolder: rig.support.url, limits: .standard, clock: ManualClock(),
            isForgetting: { _ in nil })
        #expect(await next.hasData(module: "ideas"))
        #expect(!(await next.hasData(module: "notes")))
        #expect(!fileExists(try rig.folder("notes")))
    }

    // Only slack-read going off offers, and only for a module that has stored something, once
    // the check has found it. open-links hands a module nothing it could keep.
    @Test func onlySlackReadOffersAndOnlyWithData() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        rig.service.revoked(.slackRead, module: "ideas")
        await rig.service.waitForChecks()
        #expect(rig.offers.values.isEmpty)

        await rig.set("k", .number(1))
        for permission in ModulePermission.allCases where permission != .slackRead {
            rig.service.revoked(permission, module: "ideas")
        }
        await rig.service.waitForChecks()
        #expect(rig.offers.values.isEmpty)

        rig.service.revoked(.slackRead, module: "ideas")
        #expect(rig.offers.values.isEmpty)
        await rig.service.waitForChecks()
        expectEqual(rig.offers.values, ["ideas slack-read"])
    }

    // A second loss while the check runs starts no other, so the core hears once, and a check
    // that slack-read coming back on or a Remove called off offers nothing.
    @Test func aModuleHasOneCheckAtATimeAndItCanBeCalledOff() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        await rig.set("k", .number(1))
        rig.service.revoked(.slackRead, module: "ideas")
        rig.service.revoked(.slackRead, module: "ideas")
        await rig.service.waitForChecks()
        expectEqual(rig.offers.values, ["ideas slack-read"])

        rig.service.revoked(.slackRead, module: "ideas")
        rig.service.dropOffer(module: "ideas")
        await rig.service.waitForChecks()
        expectEqual(rig.offers.values, ["ideas slack-read"])

        rig.service.revoked(.slackRead, module: "ideas")
        let forget = Task.immediate { await rig.service.forget(module: "ideas") }
        await rig.service.waitForChecks()
        await ended(forget)
        expectEqual(rig.offers.values, ["ideas slack-read"])
    }

    // A clear deletes the folder and closes the storage a set still holds, and a call that comes
    // while it runs waits for it, then starts from nothing rather than reading the old file.
    @Test func aCallDuringAClearWaitsThenFindsNothing() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        await rig.set("k", .number(1))
        await rig.service.flush()
        let old = try #require(await rig.service.storage(for: "ideas", while: { true }))
        let service = rig.service
        let ideas = rig.module()

        let clear = Task.immediate { await service.clear(module: "ideas") }
        let get = Task { await service.get(key: "k", for: ideas) }
        await expectEqual(ended(get), .success(.null))
        await ended(clear)
        #expect(!fileExists(try rig.folder()))
        if case .failure(let refusal) = await old.set("k", .number(2)) {
            expectEqual(refusal, .callFailed)
        } else {
            Issue.record("The old storage took a set after the clear.")
        }
        await rig.service.flush()
        #expect(!fileExists(try rig.folder()))
        #expect(!(await rig.service.hasData(module: "ideas")))
    }

    // A clear with no storage open deletes the folder on disk all the same, and only that
    // module's.
    @Test func aClearWithNoStorageOpenDeletesTheFolder() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        await rig.set("k", .number(1), in: "ideas")
        await rig.set("k", .number(2), in: "notes")
        await rig.service.flush()
        let next = StorageService(
            supportFolder: rig.support.url, limits: .standard, clock: ManualClock(),
            isForgetting: { _ in nil })
        await next.clear(module: "ideas")
        #expect(!fileExists(try rig.folder("ideas")))
        #expect(fileExists(try rig.folder("notes")))
        #expect(await next.hasData(module: "notes"))
    }

    // A quit's flush that comes while a clear runs waits for it, so the folder has gone by the
    // time Bifrost quits rather than being left half deleted. The clear hasn't even started its
    // delete when the flush is called.
    @Test func aQuitDuringAClearWaitsForIt() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        await rig.set("k", .number(1))
        await rig.service.flush()
        let folder = try rig.folder()
        let file = URL(filePath: folder).appending(path: "storage.json").path(percentEncoded: false)
        #expect(fileExists(file))
        let service = rig.service

        let clear = Task.immediate { await service.clear(module: "ideas") }
        await rig.service.flush()
        #expect(!fileExists(file))
        #expect(!fileExists(folder))
        await ended(clear)
    }

    // A Remove that comes while a clear runs waits for it before it deletes the folder itself,
    // so the two never delete it at once. The clear's work can't start until the test lets go of
    // the main actor, so a Remove that didn't wait would reach its delete in the same turn as it
    // starts, and one that waits only gets there once the clear has deleted the folder.
    @Test func aRemoveDuringAClearWaitsForIt() async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        await rig.set("k", .number(1))
        await rig.service.flush()
        let folder = try rig.folder()
        let file = URL(filePath: folder).appending(path: "storage.json").path(percentEncoded: false)
        #expect(fileExists(file))
        let service = rig.service
        let removed = Recorder<String>()
        service.willRemove = { removed.record("\($0) \(fileExists(folder))") }

        let clear = Task.immediate { await service.clear(module: "ideas") }
        let forget = Task.immediate { await service.forget(module: "ideas") }
        #expect(removed.values.isEmpty)
        #expect(fileExists(file))
        await ended(forget)
        expectEqual(removed.values, ["ideas false"])
        #expect(!fileExists(folder))
        await ended(clear)
    }
}

extension StorageServiceTests {
    // A folder that can't be deleted goes to the log, for a Remove and for a Clear data with no
    // storage open.
    @Test(arguments: ["Remove", "Clear data"])
    func aDeleteThatFailsIsReported(_ way: String) async throws {
        let rig = try ClearRig()
        defer { rig.support.remove() }
        let folder = try rig.folder()
        try FileManager.default.createDirectory(
            atPath: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(filePath: folder).appending(path: "storage.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder)
        }
        if way == "Remove" {
            await rig.service.forget(module: "ideas")
        } else {
            await rig.service.clear(module: "ideas")
        }
        #expect(fileExists(folder) && rig.log.values.count == 1)
        guard case .saveFailed(let what, _)? = rig.log.values.first else {
            Issue.record("The log has \(rig.log.values).")
            return
        }
        expectEqual(what, "the storage of ideas")
    }
}
