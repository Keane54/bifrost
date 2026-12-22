import BifrostFoundation
import Foundation

// A module as one of the lists under Modules keeps it (installed.json and dev-modules.json).
protocol KeptModule: Codable, Sendable, Equatable {
    // The fields of an entry this Bifrost knows. Any other is a later one's.
    static var fields: Set<String> { get }
    // Where an entry gives the module's id, and the folder on this Mac it came from.
    static var idPath: [String] { get }
    static var folderPath: [String] { get }

    var keptID: String { get }
    var manifest: ModuleManifest { get }
    // True for an entry Bifrost could have written, apart from its manifest, which is held to
    // Load's checks as the file has it.
    var isTrusted: Bool { get }
    // Takes the previous version, which Go back would return to, off the entry when it fails its
    // checks.
    mutating func dropBadPrevious()
    var lacksPrevious: Bool { get }
    // True while the module has no previous version and runs the one the entry had, so a previous
    // version of the entry this build couldn't read still goes with it.
    func keepsPrevious(of entry: Self) -> Bool
}

// A module that never has a previous version, as a dev module doesn't.
extension KeptModule {
    mutating func dropBadPrevious() {}
    var lacksPrevious: Bool { false }
    func keepsPrevious(of entry: Self) -> Bool { false }
}

// The entries of one list as the file gave them, so a save writes back what this Bifrost didn't
// change exactly as it came, down to what only a later one knows. An entry the user's module still
// matches goes back whole, one that's changed is written fresh with its own unknown fields under
// it, and one this build can't use is held: kept in its place and written back, but never among
// the modules the store trusts. Only a fresh open on a build that can read it changes that.
struct KeptEntries<Module: KeptModule>: Sendable {
    private struct Origin: Sendable {
        let module: Module
        // nil when the entry was in an older form that a save brings up to date, or has no JSON
        // form of its own.
        let raw: JSONValue?
        let unknown: UnknownFields
        // A previous version this build couldn't read.
        let previous: JSONValue?
    }

    // An entry this build can't use, and where in the list it goes.
    struct Held: Sendable {
        let index: Int
        let id: String
        fileprivate let raw: JSONValue
    }

    private var origins: [String: Origin] = [:]
    // The ids that have left the list since the open. One that comes back as another module is a
    // new install or Load, so it takes nothing from the old entry.
    private var gone: Set<String> = []
    private(set) var held: [Held] = []

    init() {}

    // MARK: The open

    // What an open found besides the entries: the modules to trust, the entries that aren't among
    // them for the log, as modules[<index>] with the id when the entry decoded, the ids whose
    // whole folder has to stay, and the folder of each previous version it couldn't read.
    struct Found: Sendable {
        var modules: [Module] = []
        var untrusted: [String] = []
        var leaving: Set<String> = []
        var previous: [String: Set<String>] = [:]
    }

    // Sorts the entries of a version 1 file. The first one with an id that can be trusted wins,
    // and with none the first that can't is held, and any other with that id goes. An entry with
    // no id Load would take can't name a module or a folder, so it goes too.
    init(_ elements: [KeptElement<Module>], found: inout Found) {
        var trusted: [Int: Origin] = [:]
        var first: [String: Int] = [:]
        for (index, element) in elements.enumerated() {
            guard let origin = Self.trusted(element) else { continue }
            trusted[index] = origin
            if first[origin.module.keptID] == nil { first[origin.module.keptID] = index }
        }
        var written = 0
        for (index, element) in elements.enumerated() {
            let shown = element.module.map { " (\(ModuleManifest.printableID($0.keptID)))" } ?? ""
            if let origin = trusted[index], first[origin.module.keptID] == index {
                let id = origin.module.keptID
                origins[id] = origin
                found.modules.append(origin.module)
                written += 1
                guard let previous = origin.previous else { continue }
                found.untrusted.append("modules[\(index)].previous\(shown)")
                if case .string(let folder)? = previous.object?["folder"],
                    InstallFolders.isFolderName(folder)
                {
                    found.previous[id, default: []].insert(folder)
                } else {
                    found.leaving.insert(id)
                }
                continue
            }
            found.untrusted.append("modules[\(index)]\(shown)")
            guard let id = element.id, ModuleManifest.isValidID(id) else { continue }
            found.leaving.insert(id)
            guard first[id] == nil, let raw = element.raw else { continue }
            first[id] = index
            held.append(Held(index: written, id: id, raw: raw))
            written += 1
        }
    }

    // The entry as one to trust, or nil. The manifest is checked as the file has it rather than as
    // the decode left it, so a key this build doesn't know can't slip past the check.
    private static func trusted(_ element: KeptElement<Module>) -> Origin? {
        guard var module = element.module, ModuleManifest.isValidID(module.keptID),
            module.isTrusted
        else { return nil }
        guard let raw = element.raw, let fields = raw.object else {
            guard ModuleStoreFiles.passesLoad(module.manifest) else { return nil }
            module.dropBadPrevious()
            return Origin(module: module, raw: nil, unknown: UnknownFields(), previous: nil)
        }
        guard var manifest = fields["manifest"]?.object else { return nil }
        // An entry from before versions came in reads as 0.0.0, and a save writes that down.
        let older = manifest["version"] == nil
        if older { manifest["version"] = .string(ModuleVersion.zero.text) }
        guard reading(manifest) == .success(.manifest(module.manifest)) else { return nil }
        module.dropBadPrevious()
        let given = fields["previous"].flatMap { $0 == .null ? nil : $0 }
        let lost = module.lacksPrevious ? given : nil
        return Origin(
            module: module, raw: older ? nil : raw,
            unknown: UnknownFields(fields, known: Module.fields), previous: lost)
    }

    private static func reading(_ manifest: [String: JSONValue])
        -> Result<ManifestReading, ManifestRefusal>
    {
        guard let data = try? JSONEncoder().encode(JSONValue.object(manifest)) else {
            return .failure(.notJSON)
        }
        return ModuleManifest.read(data, stored: true)
    }

    // MARK: Held entries

    // The held entries as their rows show them, in the list's order.
    func heldModules(on inventory: HostInventory) -> [HeldModule] {
        held.map { Self.shown($0, on: inventory) }
    }

    private static func shown(_ entry: Held, on inventory: HostInventory) -> HeldModule {
        let fields = entry.raw.object ?? [:]
        let manifest = fields["manifest"]?.object ?? [:]
        let incompatibility: Incompatibility? =
            switch reading(manifest) {
            case .success(.manifest(let manifest)): inventory.incompatibility(of: manifest)
            case .success(.later(let later)):
                if case .needsNewerBifrost(let found) = inventory.refusal(of: later) {
                    found
                } else {
                    nil
                }
            case .failure: nil
            }
        let folder = entry.raw.string(at: Module.folderPath)
        return HeldModule(
            id: entry.id, name: manifest["name"]?.string.flatMap(ModuleManifest.shownName),
            version: manifest["version"]?.string.flatMap(ModuleVersion.parse)?.text,
            folder: folder.flatMap { $0.hasPrefix("/") && !$0.utf8.contains(0) ? $0 : nil },
            why: incompatibility.map(HeldModule.Why.incompatible) ?? .unreadable)
    }

    // Takes the held entry out of the list, and gives it for a save that fails to put back.
    mutating func removeHeld(_ id: String) -> Held? {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return nil }
        return held.remove(at: index)
    }

    mutating func putBack(_ entry: Held) {
        guard !held.contains(where: { $0.id == entry.id }) else { return }
        held.insert(entry, at: held.firstIndex { $0.index > entry.index } ?? held.endIndex)
    }

    // MARK: The save

    // Notes the list the store holds now, ahead of its save.
    mutating func note(_ modules: [Module]) {
        for module in modules where gone.remove(module.keptID) != nil {
            // A module that's put back as it was, as after a Remove that didn't save, gets its
            // entry back.
            if origins[module.keptID]?.module != module { origins[module.keptID] = nil }
        }
        let listed = Set(modules.map(\.keptID))
        gone.formUnion(origins.keys.filter { !listed.contains($0) })
    }

    // Writes the modules with each held entry back in its place.
    func encode(_ modules: [Module], to list: inout any UnkeyedEncodingContainer) throws {
        var waiting = held[...]
        for module in modules {
            while let next = waiting.first, next.index <= list.count {
                try list.encode(next.raw)
                waiting.removeFirst()
            }
            guard let origin = origins[module.keptID] else {
                try list.encode(module)
                continue
            }
            if origin.module == module, let raw = origin.raw {
                try list.encode(raw)
            } else {
                let previous = module.keepsPrevious(of: origin.module) ? origin.previous : nil
                try list.encode(
                    Changed(module: module, unknown: origin.unknown, previous: previous))
            }
        }
        for entry in waiting { try list.encode(entry.raw) }
    }

    // An entry something has changed, with what this build doesn't know of it.
    private struct Changed: Encodable {
        let module: Module
        let unknown: UnknownFields
        let previous: JSONValue?

        func encode(to encoder: any Encoder) throws {
            try module.encode(to: encoder)
            if let previous {
                var container = encoder.container(keyedBy: DynamicKey.self)
                try container.encode(previous, forKey: DynamicKey(stringValue: "previous"))
            }
            try unknown.encode(to: encoder)
        }
    }
}

// One element of the list, which always decodes: the module when it does, the JSON as it came,
// nil when a value in it has no JSON form, and the id read on its own, so an entry that doesn't
// decode can still keep its place and its folder.
struct KeptElement<Module: KeptModule>: Decodable {
    let module: Module?
    let raw: JSONValue?
    let id: String?

    init(from decoder: any Decoder) throws {
        module = try? Module(from: decoder)
        raw = try? JSONValue(from: decoder)
        id = Self.string(at: Module.idPath, in: decoder)
    }

    private static func string(at path: [String], in decoder: any Decoder) -> String? {
        guard var container = try? decoder.container(keyedBy: DynamicKey.self),
            let last = path.last
        else { return nil }
        for key in path.dropLast() {
            guard
                let next = try? container.nestedContainer(
                    keyedBy: DynamicKey.self, forKey: DynamicKey(stringValue: key))
            else { return nil }
            container = next
        }
        return try? container.decode(String.self, forKey: DynamicKey(stringValue: last))
    }
}

extension JSONValue {
    // The text at the end of a path of keys, or nil.
    fileprivate func string(at path: [String]) -> String? {
        var value = self
        for key in path {
            guard let next = value.object?[key] else { return nil }
            value = next
        }
        return value.string
    }
}
