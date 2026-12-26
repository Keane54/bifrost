import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Storage's own service, on a test folder of its own with a clock that only moves when the test
// moves it, so a write only lands when the test flushes. A test stands in for the core's forget
// with a task of its own, held at a gate, which isForgetting hands each call.

// What the service asks of the core: the forget that's running, and how many times a call has
// asked for it, so a test knows a call has started waiting.
@MainActor
private final class Forgets {
    var running: Task<Void, Never>?
    private(set) var asked = 0

    func forgetting(_ id: String) -> Task<Void, Never>? {
        asked += 1
        return running
    }
}

// The run's switch, which a test turns off while a call waits.
@MainActor
private final class RunSwitch {
    var isOn = true
}

@MainActor
private struct StorageRig {
    let support: TemporaryFolder
    let forgets = Forgets()
    let service: StorageService

    init() throws {
        let support = try TemporaryFolder()
        let forgets = forgets
        self.support = support
        service = StorageService(
            supportFolder: support.url, limits: .standard, clock: ManualClock(),
            isForgetting: { forgets.forgetting($0) })
    }

    // The module as the router hands it over, on while the switch is.
    func module(_ id: String = "ideas", on: RunSwitch = RunSwitch()) -> CallingModule {
        let manifest = ModuleManifest(
            id: id, name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")], permissions: [])
        let entry = ModuleEntry(
            manifest: manifest, folder: support.appending(id), codeSha256: "",
            manifestSha256: nil, origin: .dev)
        return CallingModule(entry: entry, isOn: { on.isOn }, allows: { _ in on.isOn })
    }

    func folder(_ id: String = "ideas") throws -> URL {
        try #require(ModuleStorage.folder(for: id, in: support.url))
    }

    func file(_ id: String = "ideas") throws -> String {
        try folder(id).appending(path: "storage.json").path(percentEncoded: false)
    }

    // A forget of the module that waits at the gate before it starts, as the core's waits for the
    // newest save, handed to every call from now on.
    func forgetHeld(at gate: TestGate, _ id: String = "ideas") -> Task<Void, Never> {
        let service = service
        let forget = Task {
            await gate.pass()
            await service.forget(module: id)
        }
        forgets.running = forget
        return forget
    }
}

private func refusal(_ result: Result<Void, CallRefusal>) -> CallRefusal? {
    if case .failure(let refusal) = result { refusal } else { nil }
}

// The values the file holds.
private func storedValues(_ path: String) throws -> [String: WireValue]? {
    let file = try JSONDecoder().decode(WireValue.self, from: Data(contentsOf: URL(filePath: path)))
    guard case .object(let fields) = file, case .object(let values)? = fields["values"] else {
        return nil
    }
    return values
}

@MainActor
@Suite("Storage service", .testTimeLimit, .waitsForCleanup)
struct StorageServiceTests {
    // A forget closes the storage the module had, so a set that still holds it is refused, and
    // deletes its folder, so the module's next get starts from nothing.
    @Test func forgetClosesAndDeletesTheFolder() async throws {
        let rig = try StorageRig()
        defer { rig.support.remove() }
        let ideas = rig.module()
        #expect(refusal(await rig.service.set(key: "k", value: .number(1), for: ideas)) == nil)
        let old = try #require(await rig.service.storage(for: "ideas", while: { true }))
        await rig.service.flush()
        #expect(fileExists(try rig.file()))

        await rig.service.forget(module: "ideas")
        #expect(!fileExists(try rig.folder().path(percentEncoded: false)))
        expectEqual(refusal(await old.set("k", .number(2))), .callFailed)
        await expectEqual(rig.service.get(key: "k", for: ideas), .success(.null))
        await rig.service.flush()
        #expect(!fileExists(try rig.folder().path(percentEncoded: false)))
    }

    // Sets wait for the clock before they reach the file, and the quit's flush writes each
    // module's newest values straight away.
    @Test func flushWritesTheNewestValues() async throws {
        let rig = try StorageRig()
        defer { rig.support.remove() }
        let (ideas, notes) = (rig.module("ideas"), rig.module("notes"))
        for (key, value) in [("a", 1.0), ("a", 2.0), ("b", 3.0)] {
            let set = await rig.service.set(key: key, value: .number(value), for: ideas)
            #expect(refusal(set) == nil)
        }
        #expect(refusal(await rig.service.set(key: "c", value: .bool(true), for: notes)) == nil)
        #expect(!fileExists(try rig.file("ideas")))

        await rig.service.flush()
        try expectEqual(storedValues(rig.file("ideas")), ["a": .number(2), "b": .number(3)])
        try expectEqual(storedValues(rig.file("notes")), ["c": .bool(true)])
    }

    // A call that comes while the module's forgotten waits for the forget to end, and then finds
    // none of what the module stored before.
    @Test func aCallDuringAForgetWaitsThenFindsNothing() async throws {
        let rig = try StorageRig()
        defer { rig.support.remove() }
        let ideas = rig.module()
        #expect(refusal(await rig.service.set(key: "k", value: .number(1), for: ideas)) == nil)
        await rig.service.flush()
        let gate = TestGate()
        defer { gate.openAll() }
        let forget = rig.forgetHeld(at: gate)
        let asked = rig.forgets.asked
        let service = rig.service
        let get = Task { await service.get(key: "k", for: ideas) }
        #expect(await waitUntil { rig.forgets.asked > asked })

        gate.open()
        await expectEqual(ended(get), .success(.null))
        await ended(forget)
        #expect(!fileExists(try rig.folder().path(percentEncoded: false)))
    }

    // Storage takes no permission, so it's the run's switch that counts: a module that went off
    // while its calls waited gets null for a get and module-off for a set, which stores nothing.
    // What they wait for here isn't a forget, so the stored value is still there and only the
    // switch keeps the get from it.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async throws {
        let rig = try StorageRig()
        defer { rig.support.remove() }
        let on = RunSwitch()
        let ideas = rig.module(on: on)
        #expect(refusal(await rig.service.set(key: "k", value: .number(1), for: ideas)) == nil)
        await rig.service.flush()
        let gate = TestGate()
        defer { gate.openAll() }
        let held = Task { await gate.pass() }
        rig.forgets.running = held
        let asked = rig.forgets.asked
        let service = rig.service
        let get = Task { await service.get(key: "k", for: ideas) }
        let set = Task { await service.set(key: "k", value: .number(2), for: ideas) }
        #expect(await waitUntil { rig.forgets.asked == asked + 2 })

        on.isOn = false
        gate.open()
        await expectEqual(ended(get), .success(.null))
        expectEqual(refusal(await ended(set)), .moduleOff)
        await ended(held)
        await rig.service.flush()
        try expectEqual(storedValues(rig.file()), ["k": .number(1)])
    }

    // MARK: Through the core

    // Each module's router reaches only its own storage.
    @Test(.tags(.realProcess)) func aCallCantReachAnotherModulesStorage() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let alpha = rig.core.router(for: rig.module("alpha"), isOn: { true })
        let beta = rig.core.router(for: rig.module("beta"), isOn: { true })
        for (router, value) in [(alpha, 1.0), (beta, 2.0)] {
            let set = await rig.call(
                router, "storage.set", ["key": .string("k"), "value": .number(value)])
            expectEqual(set, .value(.null))
        }
        await expectEqual(rig.call(alpha, "storage.get", ["key": .string("k")]), .value(.number(1)))
        await expectEqual(rig.call(beta, "storage.get", ["key": .string("k")]), .value(.number(2)))
    }

    // A storage call that comes while the module's forgotten waits for the forget, then gets
    // nothing unless the module's on again, and an on module finds its old values gone.
    @Test(.tags(.realProcess)) func aStorageCallDuringAForgetWaitsForIt() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let alpha = rig.core.router(for: rig.module("alpha"), isOn: { true })
        let set = await rig.call(alpha, "storage.set", ["key": .string("k"), "value": .number(1)])
        expectEqual(set, .value(.null))
        await rig.core.waitForWrites()
        let folder = try #require(
            ModuleStorage.folder(for: "alpha", in: CoreRig.support(of: rig.folder)))
        #expect(fileExists(folder.appending(path: "storage.json").path(percentEncoded: false)))
        let core = rig.core
        let forget = core.startForget("alpha")
        let off = Task {
            await core.storageService.storage(for: "alpha", while: { false }) == nil
        }
        #expect(await ended(off))
        await ended(forget)
        #expect(!fileExists(folder.path(percentEncoded: false)))
        await expectEqual(rig.call(alpha, "storage.get", ["key": .string("k")]), .value(.null))
    }
}
