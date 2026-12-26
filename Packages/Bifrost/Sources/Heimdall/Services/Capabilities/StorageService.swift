import BifrostFoundation
import BifrostModuleHostCore
import Foundation

// Each module's own storage behind storage.json's calls: one ModuleStorage per module for as long
// as the app runs, so a Reload never has two writing the same file. A call that comes while the
// core forgets the module waits for the forget to end, and then gets nothing unless the module's
// on again. Remove closes the module's storage and deletes its folder, and the quit's flush puts
// every storage's newest values on disk. Storage needs no permission, as a module only ever
// reaches its own, so a get never fails: a module that's gone off gets null.
//
// A module with slack-read can copy what it read into its storage, and the copy stays after the
// user takes the permission away. So when slack-read goes off or Slack disconnects, the service
// checks off the main actor whether the module has stored anything, and if it has, hands it to
// the core, which asks the user whether to clear it (user decision, 2026-12-16). Only the user's
// Clear data clears it, and a call that comes while it's cleared waits for the clear.
@MainActor
package final class StorageService: StorageCalls {
    // Runs with the module and the permission it lost once a check finds the module has stored
    // something. The core sets it to put the offer on the desk.
    package var offer: @MainActor (String, ModulePermission) -> Void = { _, _ in }

    private let supportFolder: URL
    private let limits: CallLimits
    private let clock: any Clock<Duration>
    private let log: any StoreLog
    // The core's forget of the module while it runs, which a call waits for.
    private let isForgetting: @MainActor (String) -> Task<Void, Never>?
    private var storages: [String: ModuleStorage] = [:]
    // The number of each module's check of whether it has stored anything, so a second loss
    // while one runs starts no other, and a check that's been called off offers nothing. Every
    // check that hasn't ended is in checking, called off or not.
    private var checks: [String: Int] = [:]
    private var checking: [Int: Task<Void, Never>] = [:]
    private var checksMade = 0
    // Each module's clear while it runs, which a call, a check and a forget wait for.
    private var clears: [String: Task<Bool, Never>] = [:]
    // Runs with the module's id in a forget just before it deletes the folder. Only the tests set
    // it, to see whether a clear under way had ended by then.
    var willRemove: @MainActor (String) -> Void = { _ in }

    package init(
        supportFolder: URL, limits: CallLimits, clock: any Clock<Duration>,
        log: any StoreLog = SystemStoreLog(),
        isForgetting: @escaping @MainActor (String) -> Task<Void, Never>?
    ) {
        self.supportFolder = supportFolder
        self.limits = limits
        self.clock = clock
        self.log = log
        self.isForgetting = isForgetting
    }

    package func get(key: String, for module: CallingModule) async
        -> Result<WireValue, CallRefusal>
    {
        guard let storage = await storage(for: module.id, while: module.isOn) else {
            return .success(.null)
        }
        return .success(await storage.get(key))
    }

    package func set(key: String, value: WireValue, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        guard let storage = await storage(for: module.id, while: module.isOn) else {
            return .failure(.moduleOff)
        }
        return await storage.set(key, value)
    }

    // The storage leaves the map before anything awaits, and is closed before its folder goes,
    // so nothing can write the folder back once it's gone. A check under way offers nothing, and
    // a clear that runs ends first, so the two never delete the folder at once.
    package func forget(module id: String) async {
        checks[id] = nil
        let storage = storages.removeValue(forKey: id)
        _ = await clears[id]?.value
        await storage?.close()
        if let folder = ModuleStorage.folder(for: id, in: supportFolder) {
            willRemove(id)
            await ModuleStorage.remove(folder: folder, log: log)
        }
    }

    // A clear that's under way ends first, so a quit never leaves a folder half deleted.
    package func flush() async {
        for clear in Array(clears.values) { _ = await clear.value }
        for storage in storages.values { await storage.flush() }
    }

    // slack-read turned off, or lost in a Disconnect, starts a check of whether the module has
    // stored anything, and once it knows it has, the core hears so. Only slack-read offers, as
    // open-links hands a module nothing it could keep.
    package func revoked(_ permission: ModulePermission, module id: String) {
        guard permission == .slackRead, checks[id] == nil else { return }
        checksMade += 1
        let number = checksMade
        checks[id] = number
        checking[number] = Task {
            let stored = await hasData(module: id)
            checking[number] = nil
            guard checks[id] == number else { return }
            checks[id] = nil
            if stored { offer(id, permission) }
        }
    }

    // Calls off the module's check, as slack-read has come back on before it ended, so it offers
    // nothing.
    package func dropOffer(module id: String) {
        checks[id] = nil
    }

    // Waits until every check under way has ended, called off or not, and made its offer if it
    // found anything.
    func waitForChecks() async {
        while let check = checking.values.first { await check.value }
    }

    // Whether the module has stored anything it could get back: the values of its storage while
    // one's open, or else its file on disk, read without making the folder. Both reads run off
    // the main actor, and a clear that's under way ends first.
    package func hasData(module id: String) async -> Bool {
        _ = await clears[id]?.value
        if let storage = storages[id] { return !(await storage.isEmpty) }
        guard let folder = ModuleStorage.folder(for: id, in: supportFolder) else { return false }
        return await ModuleStorage.holdsValues(in: folder)
    }

    // The user's Clear data. The storage leaves the map before anything awaits, so the module's
    // next call makes a fresh one, and it's closed before its folder goes, so a set that was
    // already on its way is refused rather than written back. A call that comes meanwhile waits
    // for the clear, so nothing reads the old file before it's gone. With no storage open, the
    // folder goes all the same. False when it couldn't be deleted, and the module then still has
    // what it stored.
    @discardableResult
    package func clear(module id: String) async -> Bool {
        let storage = storages.removeValue(forKey: id)
        let previous = clears[id]
        let folder = ModuleStorage.folder(for: id, in: supportFolder)
        let work = Task {
            _ = await previous?.value
            if let storage { return await storage.clear() }
            guard let folder else { return true }
            return await ModuleStorage.remove(folder: folder, log: log)
        }
        clears[id] = work
        let cleared = await work.value
        if clears[id] == work { clears[id] = nil }
        return cleared
    }

    // The module's storage, made at its first call. A call that comes while the module's being
    // forgotten or its data cleared waits for that to finish, and then gets nothing unless the
    // module's on again.
    func storage(for id: String, while isOn: () -> Bool) async -> ModuleStorage? {
        if let pending = isForgetting(id) {
            await pending.value
            guard isOn() else { return nil }
        }
        if let clear = clears[id] {
            _ = await clear.value
            guard isOn() else { return nil }
        }
        if let storage = storages[id] { return storage }
        guard let folder = ModuleStorage.folder(for: id, in: supportFolder) else { return nil }
        let storage = ModuleStorage(folder: folder, limits: limits, clock: clock, log: log)
        storages[id] = storage
        return storage
    }
}
