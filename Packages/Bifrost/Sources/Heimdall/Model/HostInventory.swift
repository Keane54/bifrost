import BifrostModuleHostCore

// What this build of Bifrost really implements for modules: each capability it has, at the revision
// it's at, with each call's wire name and the arg keys this build takes for it, and the limits a
// module sizes what it sends by. It's the same for every module and every run, sample mode
// included, as it says nothing about the user: whether a call is allowed and whether its service is
// connected are separate facts, which the router answers on every call. A module's requires is held
// to it before any of the module's code runs, and the code line hands it to the module as
// __bifrostEnvironment.inventory. This build's own is HostInventory.current, which the generator
// writes into Capabilities.generated.swift from the specs and wire.lock.json.
package struct HostInventory: Sendable, Equatable {
    package struct Capability: Sendable, Equatable {
        package let revision: Int
        // Each call's wire name and the arg keys this build takes for it. A capability with no
        // calls of its own, such as Links, has none.
        package let calls: [String: [String]]
        // Each limit by its name in the spec: a range as its highest, a time in milliseconds and
        // text in UTF-16 units.
        package let limits: [String: Int]

        package init(revision: Int, calls: [String: [String]] = [:], limits: [String: Int] = [:]) {
            self.revision = revision
            self.calls = calls
            self.limits = limits
        }
    }

    // The shape of wire. Never raise it, add keys to wire instead: an SDK takes a schema it doesn't
    // know for no inventory at all, so every module built with today's would drop to the framework
    // baseline for good.
    package static let schema = 1

    package let capabilities: [String: Capability]

    package init(capabilities: [String: Capability]) {
        self.capabilities = capabilities
    }

    // The value the code line carries: the schema and each capability's revision, calls and limits,
    // with each call's arg keys sorted. An SDK from before the limits only reads the first two.
    package var wire: JSONValue {
        let capabilities = capabilities.mapValues { capability in
            JSONValue.object([
                "revision": .number(Double(capability.revision)),
                "calls": .object(
                    capability.calls.mapValues { .array($0.sorted().map(JSONValue.string)) }),
                "limits": .object(capability.limits.mapValues { .number(Double($0)) }),
            ])
        }
        return .object([
            "schema": .number(Double(Self.schema)), "capabilities": .object(capabilities),
        ])
    }

    // The requirements this build can't meet, sorted by capability name: a capability it doesn't
    // have at all, or has at a lower revision. A requires that came through the manifest's parse
    // only names ids, but each name is made printable anyway, as the Event log shows it.
    package func unmet(_ requires: [String: Int]) -> [UnmetRequirement] {
        let found = requires.compactMap { name, needs -> (name: String, unmet: UnmetRequirement)? in
            let has = capabilities[name]?.revision
            if let has, has >= needs { return nil }
            let unmet = UnmetRequirement(
                capability: ModuleManifest.printableID(name), needs: needs, has: has)
            return (name, unmet)
        }
        // Two names that print the same keep one order, by their own scalars.
        return found.sorted { first, second in
            guard first.unmet.capability == second.unmet.capability else {
                return first.unmet.capability < second.unmet.capability
            }
            return first.name.unicodeScalars.lexicographicallyPrecedes(second.name.unicodeScalars)
        }
        .map(\.unmet)
    }
}

extension HostInventory {
    // Why the manifest can't run on this build, or nil when it can: a requirement this build
    // can't meet, or a permission the module can't do without that this build doesn't know. Every
    // place that accepts or starts a module asks before any of the module's code runs.
    package func incompatibility(of manifest: ModuleManifest) -> Incompatibility? {
        incompatibility(
            id: manifest.id, version: manifest.version, requires: manifest.requires,
            permissions: manifest.requiredUnknown)
    }

    // Why a manifest with something only a later SDK would write can't run here. It's incompatible
    // when it says so itself, in requires or in a permission it can't do without, and with
    // everything it requires met, what this build doesn't know in it is a mistake.
    package func refusal(of later: LaterManifest) -> LoadRefusal {
        let found = incompatibility(
            id: later.id, version: later.version, requires: later.requires,
            permissions: later.requiredUnknown)
        return found.map(LoadRefusal.needsNewerBifrost) ?? .manifest(later.first)
    }

    private func incompatibility(
        id: String, version: ModuleVersion, requires: [String: Int]?, permissions: [String]
    ) -> Incompatibility? {
        let unmet = unmet(requires ?? [:])
        guard !unmet.isEmpty || !permissions.isEmpty else { return nil }
        return Incompatibility(id: id, version: version, unmet: unmet, permissions: permissions)
    }
}

// A requirement this build can't meet. Nothing names a capability by a title: a message never
// shows one and the Event log shows the id (user decision, 2026-12-17).
package struct UnmetRequirement: Sendable, Equatable {
    // The capability as the manifest names it, already made printable.
    package let capability: String
    // The revision the module needs, and the one this build has, or nil when it has none.
    package let needs: Int
    package let has: Int?

    package init(capability: String, needs: Int, has: Int?) {
        self.capability = capability
        self.needs = needs
        self.has = has
    }
}
