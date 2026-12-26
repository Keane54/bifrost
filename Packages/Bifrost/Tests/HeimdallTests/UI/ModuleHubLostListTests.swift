import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// What a module keeps when the list that names it, dev-modules.json or installed.json, can't be
// read at the next launch, and the user loads or installs the same id again.

// One list with one kind of damage, and how the id is taken again.
struct LostList: Sendable, CustomTestStringConvertible {
    enum Damage: CaseIterable { case unreadable, notJSON, laterVersion, noList }
    enum Way: CaseIterable { case load, install, reload }

    let file: String
    let damage: Damage
    let way: Way

    var testDescription: String { "\(file), \(damage), \(way)" }

    // A Reload that takes the id needs another dev module, so only installed.json has that one.
    static let all = [StoreText.dev, StoreText.installed].flatMap { file in
        Damage.allCases.flatMap { damage in
            Way.allCases.filter { $0 != .reload || file == StoreText.installed }
                .map { LostList(file: file, damage: damage, way: $0) }
        }
    }

    // True when Bifrost never saves over the damaged file, so its ids stay unknown.
    var staysClosed: Bool {
        switch damage {
        case .unreadable: true
        case .notJSON: false
        case .laterVersion, .noList: file == StoreText.installed
        }
    }

    // The refusal a closed list gives, as text, as a Load and an install have refusals of their
    // own.
    var refusal: String? {
        guard file == StoreText.installed else { return LoadRefusal.loadedListUnreadable.text }
        return way == .install
            ? InstallRefusal.couldntSave.text : LoadRefusal.installedListUnreadable.text
    }

    func damage(in support: URL) throws {
        let url = StoreText.url(file, in: support)
        switch damage {
        case .unreadable: expectEqual(chmod(url.path(percentEncoded: false), 0), 0)
        case .notJSON: try Data("{\"version\":1,".utf8).write(to: url)
        case .laterVersion:
            let later = try StoreText.read(file, in: support).setting(["version"], to: 2)
            try StoreText.write(later, as: file, in: support)
        case .noList:
            let none = try StoreText.read(file, in: support).setting(["modules"], to: 5)
            try StoreText.write(none, as: file, in: support)
        }
    }
}

@MainActor
@Suite("Module hub, lost lists", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubLostListTests {
    init() throws { try TestSandbox.require() }

    // While a list can't be saved, no id can be told to be free, so taking one is refused before
    // anything's asked or forgotten. One that Bifrost will save over can't refuse, or nothing
    // could ever go in again. There the module asks afresh, and what it stored is still there
    // after a Don't allow and after an Allow.
    @Test(arguments: LostList.all)
    func aModuleOnALostListKeepsWhatItStored(lost: LostList) async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let support = HubRig.support(of: rig.folder)
        let copy = try rig.moduleFolder("copy", id: "demo", asks: [.notify], code: "a()")
        if lost.file == StoreText.installed {
            #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        } else {
            #expect(try await rig.loadAllowing(copy) == nil)
        }
        let ideas = try rig.moduleFolder("ideas", code: "b()")
        #expect(await rig.hub.dev.load(folder: ideas) == nil)
        await expectEqual(storage("storage.set", ["value": .number(1)], on: rig.hub), .value(.null))
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        try lost.damage(in: support)

        let hub = rig.anotherHub(installs: true)
        await hub.waitForOpen()
        let core = try #require(hub.core)
        if lost.way == .reload { try rig.writeManifest(id: "demo", asks: [.notify], in: ideas) }
        let files = try prepared(asks: [.notify])
        let take = { @MainActor @Sendable (hub: ModuleHub) async -> String? in
            switch lost.way {
            case .load: await hub.dev.load(folder: copy)?.text
            case .install: await hub.installed?.install(files)?.text
            case .reload: await hub.dev.reload("ideas")?.text
            }
        }
        let folder = try #require(ModuleStorage.folder(for: "demo", in: support))
            .path(percentEncoded: false)

        let denied = await taking(on: hub, allow: false, take)
        await hub.waitForWrites()
        #expect(fileExists(folder))
        guard !lost.staysClosed else {
            #expect(!denied.asked && denied.refusal == lost.refusal)
            expectEqual(core.record("demo").grants.allowed, [.notify])
            return
        }
        #expect(denied.asked && denied.refusal != nil)
        #expect(core.record("demo").grants.allowed.isEmpty)

        let allowed = await taking(on: hub, allow: true, take)
        #expect(allowed.asked && allowed.refusal == nil)
        expectEqual(core.record("demo").grants.allowed, [.notify])
        await expectEqual(storage("storage.get", on: hub), .value(.number(1)))
    }

    // Takes the id and answers what it asks, and gives whether it asked and the refusal's text.
    private func taking(
        on hub: ModuleHub, allow: Bool,
        _ take: @escaping @MainActor @Sendable (ModuleHub) async -> String?
    ) async -> (asked: Bool, refusal: String?) {
        let task = Task { await take(hub) }
        let end = TaskEnd(task)
        #expect(await waitUntil { end.ended || hub.core?.desk.current != nil })
        let item = hub.core?.desk.current
        if let item { hub.core?.desk.answer(allow, item: item.id) }
        return (item != nil, await task.value)
    }

    // A storage call of demo's for the key k.
    private func storage(
        _ name: String, _ more: [String: WireValue] = [:], on hub: ModuleHub
    ) async -> CallOutcome? {
        guard let demo = hub.entry("demo"), let core = hub.core else { return nil }
        let args = more.merging(["key": .string("k")]) { given, _ in given }
        return await core.router(for: demo, isOn: { true }).answer(
            name: name, args: .object(args))
    }
}
