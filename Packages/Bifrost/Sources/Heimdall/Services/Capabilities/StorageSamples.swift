import BifrostModuleHostCore
import Foundation

// A sample mode run's answers to storage.json's calls, from the run's own storage in memory, so
// nothing it stores reaches the module's real storage.
@MainActor
package final class StorageSamples: StorageCalls {
    private let storage: SampleStorage

    // Nonisolated, so a sample run's services, which aren't made on the main actor, can make it
    // from the storage it's handed.
    package nonisolated init(_ storage: SampleStorage) {
        self.storage = storage
    }

    package func get(key: String, for module: CallingModule) async
        -> Result<WireValue, CallRefusal>
    {
        .success(storage.get(key))
    }

    package func set(key: String, value: WireValue, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        storage.set(key, value)
    }
}

// A sample mode run's storage, which only lives in memory: it starts from the sample file's
// values, takes sets and gets for the rest of the run and is gone when the run ends, so the next
// run starts from the file again and nothing reaches the module's real storage. It keeps the real
// storage's cap, measured the same way, so a module that fills its storage here fills it for real
// too.
@MainActor
package final class SampleStorage {
    private let limits: CallLimits
    private var values: [String: WireValue] = [:]
    // The bytes each entry takes in the compact JSON of the values, and their sum.
    private var sizes: [String: Int] = [:]
    private var entryBytes = 0

    package init(_ values: [String: WireValue], limits: CallLimits) {
        self.limits = limits
        for (key, value) in values where value != .null {
            guard let size = ModuleStorage.entrySize(key, value) else { continue }
            self.values[key] = value
            sizes[key] = size
            entryBytes += size
        }
    }

    package func get(_ key: String) -> WireValue {
        values[key] ?? .null
    }

    // As the real storage's set: null removes the key, and a value that would take the values
    // past the cap is refused with storage-full and changes nothing.
    package func set(_ key: String, _ value: WireValue) -> Result<Void, CallRefusal> {
        let old = sizes[key]
        guard value != .null else {
            if let old {
                values[key] = nil
                sizes[key] = nil
                entryBytes -= old
            }
            return .success(())
        }
        guard let size = ModuleStorage.entrySize(key, value) else { return .failure(.badInput) }
        let count = values.count + (old == nil ? 1 : 0)
        guard ModuleStorage.totalBytes(entryBytes - (old ?? 0) + size, count: count)
            <= limits.storageBytes
        else { return .failure(.storageFull) }
        values[key] = value
        sizes[key] = size
        entryBytes += size - (old ?? 0)
        return .success(())
    }
}
