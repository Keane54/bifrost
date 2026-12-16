import BifrostModuleHostCore
import Foundation

// Each module's own storage behind storage.json's calls: one ModuleStorage per module for as long
// as the app runs, so a Reload never has two writing the same file. A call that comes while the
// core forgets the module waits for the forget to end, and then gets nothing unless the module's
// on again. Remove closes the module's storage and deletes its folder, and the quit's flush puts
// every storage's newest values on disk. Storage needs no permission, as a module only ever
// reaches its own, so a get never fails: a module that's gone off gets null.
@MainActor
package final class StorageService: StorageCalls {
    private let supportFolder: URL
    private let limits: CallLimits
    private let clock: any Clock<Duration>
    // The core's forget of the module while it runs, which a call waits for.
    private let isForgetting: @MainActor (String) -> Task<Void, Never>?
    private var storages: [String: ModuleStorage] = [:]

    package init(
        supportFolder: URL, limits: CallLimits, clock: any Clock<Duration>,
        isForgetting: @escaping @MainActor (String) -> Task<Void, Never>?
    ) {
        self.supportFolder = supportFolder
        self.limits = limits
        self.clock = clock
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
    // so nothing can write the folder back once it's gone.
    package func forget(module id: String) async {
        let storage = storages.removeValue(forKey: id)
        await storage?.close()
        if let folder = ModuleStorage.folder(for: id, in: supportFolder) {
            await ModuleStorage.remove(folder: folder)
        }
    }

    package func flush() async {
        for storage in storages.values { await storage.flush() }
    }

    // The module's storage, made at its first call. A call that comes while the module's being
    // forgotten waits for that to finish, and then gets nothing unless the module's on again.
    func storage(for id: String, while isOn: () -> Bool) async -> ModuleStorage? {
        if let pending = isForgetting(id) {
            await pending.value
            guard isOn() else { return nil }
        }
        if let storage = storages[id] { return storage }
        guard let folder = ModuleStorage.folder(for: id, in: supportFolder) else { return nil }
        let storage = ModuleStorage(folder: folder, limits: limits, clock: clock)
        storages[id] = storage
        return storage
    }
}
