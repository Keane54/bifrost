import BifrostModuleHostCore

// What this build of Bifrost really implements for modules: each capability it has, at the
// revision it's at, with each call's wire name and the arg keys this build takes for it. It's the
// same for every module and every run, sample mode included, as it says nothing about the user:
// whether a call is allowed and whether its service is connected are separate facts, which the
// router answers on every call. A module's requires is held to it before any of the module's code
// runs, and the code line hands it to the module as __bifrostEnvironment.inventory.
package struct HostInventory: Sendable, Equatable {
    package struct Capability: Sendable, Equatable {
        // The name people see, such as Bifrost Data.
        package let title: String
        package let revision: Int
        // Each call's wire name and the arg keys this build takes for it. A capability with no
        // calls of its own, such as Links, has none.
        package let calls: [String: [String]]

        package init(title: String, revision: Int, calls: [String: [String]] = [:]) {
            self.title = title
            self.revision = revision
            self.calls = calls
        }
    }

    // A Bifrost release that bundles the module host, with the revision of each capability it
    // ships, as the release table records it.
    package struct ReleaseRow: Sendable, Equatable {
        package let bifrost: String
        package let capabilities: [String: Int]

        package init(bifrost: String, capabilities: [String: Int]) {
            self.bifrost = bifrost
            self.capabilities = capabilities
        }
    }

    // The shape of wire. A field added later keeps it, and only a change an older SDK would misread
    // moves it on, as an SDK takes a schema it doesn't know for no inventory at all.
    package static let schema = 1

    // This build's own, which the app's installs, Loads and starts check against and every code
    // line carries.
    package static let current = build

    package let capabilities: [String: Capability]
    // Every release that bundles the module host, oldest first, from real release metadata, which
    // is how a refusal knows a release to name. No release table exists yet, so this build knows
    // none.
    package let releases: [ReleaseRow]

    package init(capabilities: [String: Capability], releases: [ReleaseRow] = []) {
        self.capabilities = capabilities
        self.releases = releases
    }

    // The value the code line carries: the schema and each capability's revision and calls, with
    // each call's arg keys sorted. Titles stay out, as they're for Bifrost's own texts.
    package var wire: JSONValue {
        let capabilities = capabilities.mapValues { capability in
            JSONValue.object([
                "revision": .number(Double(capability.revision)),
                "calls": .object(
                    capability.calls.mapValues { .array($0.sorted().map(JSONValue.string)) }),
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
            let has = capabilities[name]
            if let has, has.revision >= needs { return nil }
            let unmet = UnmetRequirement(
                capability: ModuleManifest.printableID(name), title: has?.title, needs: needs,
                has: has?.revision)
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
    // Why the manifest can't run on this build, or nil when it can. Every place that accepts or
    // starts a module asks before any of the module's code runs.
    package func incompatibility(of manifest: ModuleManifest) -> Incompatibility? {
        guard let requires = manifest.requires else { return nil }
        let unmet = unmet(requires)
        guard !unmet.isEmpty else { return nil }
        return Incompatibility(
            id: manifest.id, version: manifest.version, unmet: unmet,
            minimumRelease: minimumRelease(meeting: requires))
    }

    // The first release that meets every requirement, or nil when none is known to.
    package func minimumRelease(meeting requires: [String: Int]) -> String? {
        let row = releases.first { row in
            requires.allSatisfy { name, needs in (row.capabilities[name] ?? 0) >= needs }
        }
        return row?.bifrost
    }
}

// A requirement this build can't meet.
package struct UnmetRequirement: Sendable, Equatable {
    // The capability as the manifest names it, already made printable.
    package let capability: String
    // Its title, or nil when this build doesn't have the capability.
    package let title: String?
    // The revision the module needs, and the one this build has, or nil when it has none.
    package let needs: Int
    package let has: Int?

    package init(capability: String, title: String?, needs: Int, has: Int?) {
        self.capability = capability
        self.title = title
        self.needs = needs
        self.has = has
    }
}
