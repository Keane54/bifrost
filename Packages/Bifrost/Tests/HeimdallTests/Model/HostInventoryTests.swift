import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// This build's inventory with Slack at revision 2, which plays a later Bifrost than this one, and
// a requires that only that later one meets.
let laterInventory = HostInventory.current.with("slack", at: 2)
let laterRequires = #"{"slack":2}"#

extension HostInventory {
    // The same inventory with the capability at another revision.
    func with(_ name: String, at revision: Int) -> HostInventory {
        var capabilities = self.capabilities
        if let capability = capabilities[name] {
            capabilities[name] = Capability(revision: revision, calls: capability.calls)
        }
        return HostInventory(capabilities: capabilities, releases: releases)
    }
}

// The case table the harness's own requirement check reads too: an inventory in the shape the
// code line carries, release rows in releases.json's shape, the id and version of the module that
// requires, and requirements with the unmet list each one gives, the Event log line its refusal
// writes and the release it names, or none of those when it's met.
private struct RequiresTable {
    let inventory: JSONValue
    let releases: [HostInventory.ReleaseRow]
    let module: (id: String, version: String)
    let cases: [Case]

    struct Case {
        let name: String
        let requires: [String: Int]
        let unmet: [ExpectedUnmet]
        let logLine: String?
        let minimumRelease: String?
    }

    struct ExpectedUnmet: Equatable {
        let capability: String
        let needs: Int
        let has: Int?
    }

    static func read() throws -> RequiresTable {
        let file = try Repo.root()
            .appending(path: "modules/protocol/test/fixtures/requires-cases.json")
        let table = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        guard case .object(let top) = table, let inventory = top["inventory"],
            let releases = top["releases"],
            case .object(let module)? = top["module"], case .string(let id)? = module["id"],
            case .string(let version)? = module["version"],
            case .array(let items)? = top["cases"]
        else { throw Unreadable() }
        let cases = try items.map { item in
            guard case .object(let fields) = item, case .string(let name)? = fields["name"],
                case .object(let requires)? = fields["requires"],
                case .array(let unmet)? = fields["unmet"], let line = fields["logLine"],
                let release = fields["minimumRelease"]
            else { throw Unreadable() }
            var minimumRelease: String?
            if case .string(let named) = release { minimumRelease = named }
            return Case(
                name: name, requires: try requires.mapValues(whole),
                unmet: try unmet.map(expected),
                // A long line is kept as pieces that join to it, as a JSON string can't wrap.
                logLine: line == .null ? nil : try strings(line).joined(),
                minimumRelease: minimumRelease)
        }
        return RequiresTable(
            inventory: inventory, releases: try releaseRows(releases), module: (id, version),
            cases: cases)
    }

    // The table's module, requiring what the case requires.
    func manifest(requiring requires: [String: Int]) throws -> ModuleManifest {
        guard let version = ModuleVersion.parse(module.version) else { throw Unreadable() }
        return ModuleManifest(
            id: module.id, name: module.id, framework: 1,
            panels: [ModulePanel(id: "main", title: "A")], requires: requires, version: version)
    }

    // The inventory as Bifrost holds it.
    func hostInventory() throws -> HostInventory {
        guard case .object(let top) = inventory,
            case .object(let capabilities)? = top["capabilities"]
        else { throw Unreadable() }
        var found: [String: HostInventory.Capability] = [:]
        for (name, value) in capabilities {
            guard case .object(let fields) = value, let revision = fields["revision"],
                case .object(let calls)? = fields["calls"]
            else { throw Unreadable() }
            found[name] = HostInventory.Capability(
                revision: try whole(revision), calls: try calls.mapValues(strings))
        }
        return HostInventory(capabilities: found, releases: releases)
    }

    private static func expected(_ value: JSONValue) throws -> ExpectedUnmet {
        guard case .object(let fields) = value,
            case .string(let capability)? = fields["capability"],
            let needs = fields["needs"], let has = fields["has"]
        else { throw Unreadable() }
        return ExpectedUnmet(
            capability: capability, needs: try whole(needs),
            has: has == .null ? nil : try whole(has))
    }

    struct Unreadable: Error {}
}

private func strings(_ value: JSONValue) throws -> [String] {
    guard case .array(let items) = value else { throw RequiresTable.Unreadable() }
    return try items.map { item in
        guard case .string(let text) = item else { throw RequiresTable.Unreadable() }
        return text
    }
}

// Release rows as releases.json writes them, each Bifrost version with the revision of each
// capability it ships. Swift only reads the capabilities, so the core's revision is left out.
private func releaseRows(_ value: JSONValue) throws -> [HostInventory.ReleaseRow] {
    guard case .array(let rows) = value else { throw RequiresTable.Unreadable() }
    return try rows.map { row in
        guard case .object(let fields) = row, case .string(let bifrost)? = fields["bifrost"],
            case .object(let capabilities)? = fields["capabilities"]
        else { throw RequiresTable.Unreadable() }
        return HostInventory.ReleaseRow(
            bifrost: bifrost, capabilities: try capabilities.mapValues(whole))
    }
}

private func whole(_ value: JSONValue) throws -> Int {
    guard case .number(let number) = value, let whole = Int(exactly: number) else {
        throw RequiresTable.Unreadable()
    }
    return whole
}

// The value as the protocol's lines write it, compact with sorted keys.
private func line(_ value: JSONValue) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

// A JSON file in the repo, such as the catalogue or the lock.
private func repoJSON(_ path: String) throws -> [String: JSONValue] {
    let data = try Data(contentsOf: Repo.root().appending(path: path))
    guard case .object(let top) = try JSONDecoder().decode(JSONValue.self, from: data) else {
        throw RequiresTable.Unreadable()
    }
    return top
}

// What modules/protocol/wire.lock.json says of each capability, which the generator keeps from
// the specs: its revision, and each call its surface has with the permission it needs and its
// arg keys, sorted.
private struct LockedCapability {
    let revision: Int
    let calls: [String: (permission: String?, args: [String])]

    static func read() throws -> [String: LockedCapability] {
        let lock = try repoJSON("modules/protocol/wire.lock.json")
        guard case .object(let entries)? = lock["capabilities"] else {
            throw RequiresTable.Unreadable()
        }
        return try entries.mapValues { entry -> LockedCapability in
            guard case .object(let fields) = entry, let revision = fields["revision"],
                case .object(let surface)? = fields["surface"],
                case .object(let calls)? = surface["calls"]
            else { throw RequiresTable.Unreadable() }
            let read = try calls.mapValues { call -> (permission: String?, args: [String]) in
                guard case .object(let parts) = call, case .object(let args)? = parts["args"]
                else { throw RequiresTable.Unreadable() }
                var permission: String?
                if case .string(let id)? = parts["permission"] { permission = id }
                return (permission: permission, args: args.keys.sorted())
            }
            return LockedCapability(revision: try whole(revision), calls: read)
        }
    }
}

@Suite("Host inventory")
struct HostInventoryTests {
    // Each case's unmet list, in order.
    @Test func unmetFollowsTheSharedCases() throws {
        let table = try RequiresTable.read()
        let inventory = try table.hostInventory()
        #expect(table.cases.count >= 8)
        for each in table.cases {
            let seen = inventory.unmet(each.requires).map {
                RequiresTable.ExpectedUnmet(capability: $0.capability, needs: $0.needs, has: $0.has)
            }
            #expect(seen == each.unmet, "\(each.name)")
        }
    }

    // Each case's refusal writes the Event log line the table gives, word for word, so the
    // harness's own check can be held to the same line (user decision, 2026-12-17), and a case
    // that's met writes none.
    @Test func theLogLineFollowsTheSharedCases() throws {
        let table = try RequiresTable.read()
        let inventory = try table.hostInventory()
        #expect(table.cases.filter { $0.logLine != nil }.count >= 4)
        for each in table.cases {
            let found = inventory.incompatibility(of: try table.manifest(requiring: each.requires))
            #expect(found?.logLine == each.logLine, "\(each.name)")
        }
    }

    // wire is the inventory exactly as the code line carries it: the case table's own inventory
    // comes back byte for byte, and a small one gives this JSON, with its arg keys sorted.
    @Test func wireIsTheCodeLinesJSON() throws {
        let table = try RequiresTable.read()
        #expect(try line(table.hostInventory().wire) == line(table.inventory))
        let small = HostInventory(capabilities: [
            "links": .init(revision: 1),
            "storage": .init(
                revision: 1, calls: ["storage.set": ["value", "key"], "storage.get": ["key"]]),
        ])
        #expect(
            try line(small.wire)
                == #"{"capabilities":{"links":{"calls":{},"revision":1},"storage":{"calls":"#
                + #"{"storage.get":["key"],"storage.set":["key","value"]},"revision":1}},"#
                + #""schema":1}"#)
        let empty = try line(HostInventory(capabilities: [:]).wire)
        #expect(empty == #"{"capabilities":{},"schema":1}"#)
    }

    // With the case table's release row, a refusal names the first release that meets every
    // requirement, and its texts say so, while a refusal no row can meet keeps the general texts
    // and never tells anyone to update (user decision, 2026-12-17). The table has both.
    @Test func theMinimumReleaseFollowsTheSharedCases() throws {
        let table = try RequiresTable.read()
        let inventory = try table.hostInventory()
        #expect(!inventory.releases.isEmpty)
        let refused = table.cases.filter { $0.logLine != nil }
        #expect(refused.contains { $0.minimumRelease != nil })
        #expect(refused.contains { $0.minimumRelease == nil })
        let version = table.module.version
        for each in table.cases {
            let manifest = try table.manifest(requiring: each.requires)
            let found = inventory.incompatibility(of: manifest)
            #expect(found?.minimumRelease == each.minimumRelease, "\(each.name)")
            guard let found else { continue }
            if let release = each.minimumRelease {
                #expect(found.text == "Requires Bifrost \(release) or later.", "\(each.name)")
                #expect(
                    found.updateText(keeping: "1.4.2")
                        == "\(version) requires Bifrost \(release). Keeping 1.4.2.", "\(each.name)")
                #expect(found.goBackText == "Previous version requires Bifrost \(release).")
            } else {
                #expect(found.text == "Incompatible with this version of Bifrost.", "\(each.name)")
                #expect(
                    found.updateText(keeping: "1.4.2")
                        == "\(version) is incompatible. Keeping 1.4.2.", "\(each.name)")
                #expect(found.goBackText == "Previous version incompatible with Bifrost.")
            }
        }
    }

    // HostInventory.current has each row modules/protocol/releases.json records, oldest first,
    // which is the only place a refusal's release comes from, and the catalogue has the same rows
    // and baseline for the CLI.
    @Test func currentHasTheReleaseTablesRows() throws {
        let table = try repoJSON("modules/protocol/releases.json")
        let rows = try #require(table["releases"])
        #expect(HostInventory.current.releases == (try releaseRows(rows)))
        let catalogue = try repoJSON("modules/framework/src/client/generated/catalogue.json")
        #expect(catalogue["releases"] == rows)
        #expect(catalogue["baselines"] == table["baselines"])
    }

    // HostInventory.current is the catalogue's inventory, which the SDK's tools and the
    // framework's harness read too, so all three hold the one value the generator makes.
    @Test func currentIsTheCataloguesInventory() throws {
        let catalogue = try repoJSON("modules/framework/src/client/generated/catalogue.json")
        let inventory = try #require(catalogue["inventory"])
        #expect(try line(HostInventory.current.wire) == line(inventory))
    }

    // This build has each capability wire.lock.json has, at the lock's revision, with the calls
    // and arg keys the lock's surface gives it, so neither a revision nor a call can drift from the
    // history the generator keeps. The revisions come from the lock, never typed in here.
    @Test func currentIsWhatTheLockSays() throws {
        let locked = try LockedCapability.read()
        let current = HostInventory.current
        #expect(locked.count >= 7)
        #expect(Set(current.capabilities.keys) == Set(locked.keys))
        for (name, entry) in locked {
            let has = current.capabilities[name]
            #expect(has?.revision == entry.revision, "\(name)")
            #expect(has?.calls == entry.calls.mapValues(\.args), "\(name)")
        }
        let jobs = try #require(locked["jobs"]?.revision)
        #expect(current.unmet(["jobs": jobs]) == [])
        #expect(
            current.unmet(["jobs": jobs + 1])
                == [UnmetRequirement(capability: "jobs", needs: jobs + 1, has: jobs)])
    }

    // Every call this build lists is one Heimdall's router knows, needing the permission the lock
    // gives it, and every name the router's generated calls have is listed under its capability,
    // so a module is never told of a call that would come back unknown-call, or left without one
    // that works. A capability with calls that this table leaves out fails too.
    @Test func everyCallIsOneTheRouterKnows() throws {
        let known: [String: [String]] = [
            "storage": StorageCall.Name.allCases.map(\.rawValue),
            "notify": NotifyCall.Name.allCases.map(\.rawValue),
            "bifrost-data": BifrostDataCall.Name.allCases.map(\.rawValue),
            "jobs": JobsCall.Name.allCases.map(\.rawValue),
            "discuss": DiscussCall.Name.allCases.map(\.rawValue),
            "slack": SlackCall.Name.allCases.map(\.rawValue),
        ]
        let current = HostInventory.current.capabilities
        let called = current.filter { !$0.value.calls.isEmpty }
        #expect(Set(called.keys) == Set(known.keys))
        for (name, calls) in known {
            #expect(Set(current[name]?.calls.keys.map { $0 } ?? []) == Set(calls), "\(name)")
        }
        let locked = try LockedCapability.read()
        for (name, capability) in current {
            for wire in capability.calls.keys {
                let permission = locked[name]?.calls[wire]?.permission
                let needs = permission.flatMap(ModulePermission.init(rawValue:))
                #expect(permission == nil || needs != nil, "\(wire)")
                #expect(ModuleCall.permission(forName: wire) == .some(needs), "\(wire)")
            }
        }
    }

    // Each example in the specs calls a call its capability lists, with arg keys that call takes,
    // apart from the ones that show a name or its args being turned away.
    @Test func eachExampleFitsItsCall() {
        let capabilities = HostInventory.current.capabilities
        let fitting = CapabilityExamples.all.filter {
            $0.outcome != .refused("unknown-call") && $0.outcome != .refused("bad-input")
        }
        #expect(fitting.count >= 30)
        for example in fitting {
            let keys = capabilities[example.capability]?.calls[example.call]
            #expect(keys != nil, "\(example.capability): \(example.call)")
            guard let keys, case .object(let args) = example.args else { continue }
            #expect(Set(args.keys).isSubset(of: keys), "\(example.call): \(args.keys.sorted())")
        }
    }
}
