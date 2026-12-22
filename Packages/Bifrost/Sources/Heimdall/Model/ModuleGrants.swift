import BifrostFoundation

// What the user made of an approval's optional permissions besides pressing Allow: the ones they
// switched off, and the ones they'd turned off before and switched on again there.
package struct PermissionChoice: Sendable, Equatable {
    package var declined: Set<ModulePermission>
    package var restored: Set<ModulePermission>

    package init(
        declined: Set<ModulePermission> = [], restored: Set<ModulePermission> = []
    ) {
        self.declined = declined
        self.restored = restored
    }
}

// What the user allowed for one module, kept in heimdall.json. allowed holds what the last Allow
// gave and removed what the user turned off in Settings, which stays off through Reloads until
// they turn it back on. A permission sits in one of the two at most. The unknown ones are the ids
// of permissions only a later Bifrost has, which mean nothing here and are kept for it, so what
// the user answered there still stands once Bifrost is back on it.
package struct ModuleGrants: Codable, Sendable, Equatable {
    package var allowed: Set<ModulePermission>
    package var removed: Set<ModulePermission>
    package private(set) var unknownAllowed: Set<String>
    package private(set) var unknownRemoved: Set<String>
    // The fields only a later Bifrost knows, which each save writes back, as one of them could
    // narrow what's allowed.
    private(set) var unknownFields: UnknownFields

    package init() {
        allowed = []
        removed = []
        unknownAllowed = []
        unknownRemoved = []
        unknownFields = UnknownFields()
    }

    // True while the manifest asks for the permission and the user allowed it and hasn't removed
    // it. llm-jobs-auto only starts jobs, so it needs llm-jobs too.
    package func has(_ permission: ModulePermission, in manifest: ModuleManifest) -> Bool {
        guard manifest.permissions.contains(where: { $0.permission == permission }),
            allowed.contains(permission), !removed.contains(permission)
        else { return false }
        return permission != .jobsAuto || has(.jobs, in: manifest)
    }

    // What the manifest asks for that the user hasn't answered yet, in the order the approval
    // lists them. One they removed isn't asked again, and a manifest that asks for nothing needs
    // no approval.
    package func unapproved(in manifest: ModuleManifest) -> [ModulePermission] {
        manifest.permissions.map(\.permission)
            .filter { !allowed.contains($0) && !removed.contains($0) }
            .sorted()
    }

    // Allow gives exactly what the manifest asks for, apart from what the user removed, or
    // switched off in the approval, which counts as removed from then on. Only an optional
    // permission has a switch there. A grant the manifest has dropped goes, so it's asked again if
    // a later version wants it back, and so does an unknown id it no longer asks for.
    package mutating func allow(
        _ manifest: ModuleManifest, choice: PermissionChoice = PermissionChoice()
    ) {
        let optional = Set(manifest.permissions.filter(\.optional).map(\.permission))
        removed.formUnion(choice.declined.intersection(optional))
        removed.subtract(choice.restored.intersection(optional))
        allowed = Set(manifest.permissions.map(\.permission)).subtracting(removed)
        let asked = Set(manifest.unknownPermissions.map(\.id))
        unknownAllowed.formIntersection(asked)
        unknownRemoved.formIntersection(asked)
    }

    // Not now at a module's start: what the manifest asks for that the user hadn't answered counts
    // as turned off, so it isn't asked again and Settings has a switch for it.
    mutating func refuse(_ manifest: ModuleManifest) {
        removed.formUnion(unapproved(in: manifest))
    }

    // A switch in Settings: off takes the permission away at once, and on gives it back, which
    // the core does only after the user's Allow.
    package mutating func set(_ permission: ModulePermission, on: Bool) {
        if on {
            removed.remove(permission)
            allowed.insert(permission)
        } else {
            allowed.remove(permission)
            removed.insert(permission)
        }
    }
}

extension ModuleGrants {
    private enum CodingKeys: String, CodingKey {
        case allowed, removed
    }

    // True while the module may do anything, here or on a later Bifrost.
    var allowsAnything: Bool { !allowed.isEmpty || !unknownAllowed.isEmpty }

    // True once the user has allowed or turned off anything, here or on a later Bifrost.
    var holdsAnswer: Bool { allowsAnything || !removed.isEmpty || !unknownRemoved.isEmpty }

    // The id of every permission the user has allowed or turned off, here or on a later Bifrost.
    var answered: Set<String> {
        Set(allowed.union(removed).map(\.rawValue)).union(unknownAllowed).union(unknownRemoved)
    }

    // Takes back everything that was allowed, with no answer in its place, so the module asks
    // again. What the user turned off stays off.
    mutating func withdraw() {
        allowed = []
        unknownAllowed = []
    }

    // An id this version doesn't know, from a later Bifrost, is kept apart and gives the module
    // nothing, and one no Bifrost could have written is dropped. One that a hand-edited file put
    // in both lists counts as removed.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let off = try container.decodeIfPresent([String].self, forKey: .removed) ?? []
        let on = try container.decodeIfPresent([String].self, forKey: .allowed) ?? []
        removed = Self.known(off)
        allowed = Self.known(on).subtracting(removed)
        unknownRemoved = Self.unknown(off)
        unknownAllowed = Self.unknown(on).subtracting(unknownRemoved)
        // One with no JSON form can't be kept, and isn't worth the user's answers.
        unknownFields =
            (try? UnknownFields(from: decoder, known: CodingKeys.self)) ?? UnknownFields()
    }

    // Each list goes out in the order the approval lists them, with the unknown ones sorted after
    // those, so a save only changes the file when a grant does.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.ids(allowed, unknownAllowed), forKey: .allowed)
        try container.encode(Self.ids(removed, unknownRemoved), forKey: .removed)
        try unknownFields.encode(to: encoder)
    }

    private static func known(_ ids: [String]) -> Set<ModulePermission> {
        Set(ids.compactMap(ModulePermission.init(rawValue:)))
    }

    private static func unknown(_ ids: [String]) -> Set<String> {
        Set(
            ids.filter {
                ModulePermission(rawValue: $0) == nil && UnknownPermission.isWellFormed($0)
            })
    }

    private static func ids(_ known: Set<ModulePermission>, _ unknown: Set<String>) -> [String] {
        known.sorted().map(\.rawValue) + unknown.sorted()
    }
}
