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
            capabilities[name] = Capability(
                title: capability.title, revision: revision, calls: capability.calls)
        }
        return HostInventory(capabilities: capabilities, releases: releases)
    }
}

// The case table the harness's own requirement check reads too: an inventory in the shape the
// code line carries, and requirements with the unmet list each one gives.
private struct RequiresTable {
    let inventory: JSONValue
    let cases: [(name: String, requires: [String: Int], unmet: [ExpectedUnmet])]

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
            case .array(let items)? = top["cases"]
        else { throw Unreadable() }
        let cases = try items.map { item in
            guard case .object(let fields) = item, case .string(let name)? = fields["name"],
                case .object(let requires)? = fields["requires"],
                case .array(let unmet)? = fields["unmet"]
            else { throw Unreadable() }
            return (
                name: name, requires: try requires.mapValues(whole),
                unmet: try unmet.map(expected)
            )
        }
        return RequiresTable(inventory: inventory, cases: cases)
    }

    // The inventory as Bifrost holds it, with each capability's name standing in for its title.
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
                title: name, revision: try whole(revision), calls: try calls.mapValues(strings))
        }
        return HostInventory(capabilities: found)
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

@Suite("Host inventory")
struct HostInventoryTests {
    // Each case's unmet list, in order, with a title only where the build has the capability.
    @Test func unmetFollowsTheSharedCases() throws {
        let table = try RequiresTable.read()
        let inventory = try table.hostInventory()
        #expect(table.cases.count >= 8)
        for (name, requires, expected) in table.cases {
            let unmet = inventory.unmet(requires)
            let seen = unmet.map {
                RequiresTable.ExpectedUnmet(capability: $0.capability, needs: $0.needs, has: $0.has)
            }
            #expect(seen == expected, "\(name)")
            for each in unmet {
                let title = inventory.capabilities[each.capability]?.title
                let expected = each.has == nil ? nil : title
                #expect(each.title == expected, "\(name): \(each.capability)")
            }
        }
    }

    // wire is the inventory exactly as the code line carries it: the case table's own inventory
    // comes back byte for byte, and a small one gives this JSON, titles left out and arg keys
    // sorted.
    @Test func wireIsTheCodeLinesJSON() throws {
        let table = try RequiresTable.read()
        #expect(try line(table.hostInventory().wire) == line(table.inventory))
        let small = HostInventory(capabilities: [
            "links": .init(title: "Links", revision: 1),
            "storage": .init(
                title: "Storage", revision: 1,
                calls: ["storage.set": ["value", "key"], "storage.get": ["key"]]),
        ])
        #expect(
            try line(small.wire)
                == #"{"capabilities":{"links":{"calls":{},"revision":1},"storage":{"calls":"#
                + #"{"storage.get":["key"],"storage.set":["key","value"]},"revision":1}},"#
                + #""schema":1}"#)
        let empty = try line(HostInventory(capabilities: [:]).wire)
        #expect(empty == #"{"capabilities":{},"schema":1}"#)
    }

    // This build has every capability its specs give, at the revisions wire.lock.json records,
    // with the titles the user approved on 2026-12-17.
    @Test func thisBuildsInventory() {
        let current = HostInventory.current
        #expect(current.capabilities.mapValues(\.revision) == [
            "storage": 1, "notify": 1, "bifrost-data": 1, "jobs": 2, "discuss": 1, "slack": 1,
            "links": 1,
        ])
        #expect(current.capabilities.mapValues(\.title) == [
            "storage": "Storage", "notify": "Notifications", "bifrost-data": "Bifrost Data",
            "jobs": "Jobs", "discuss": "Discuss", "slack": "Slack", "links": "Links",
        ])
        #expect(current.unmet(["slack": 1, "jobs": 2]) == [])
        #expect(
            current.unmet(["slack": 2])
                == [UnmetRequirement(capability: "slack", title: "Slack", needs: 2, has: 1)])
    }

    // Every call this build lists is one Heimdall's router knows, and every call the router knows
    // is listed, so a module is never told of a call that would come back unknown-call, or left
    // without one that works.
    @Test func everyCallIsOneTheRouterKnows() {
        let listed = HostInventory.current.capabilities.values.flatMap(\.calls.keys)
        for name in listed {
            #expect(ModuleCall.permission(forName: name) != nil, "\(name)")
        }
        let known =
            StorageCall.Name.allCases.map(\.rawValue) + NotifyCall.Name.allCases.map(\.rawValue)
            + BifrostDataCall.Name.allCases.map(\.rawValue) + JobsCall.Name.allCases.map(\.rawValue)
            + DiscussCall.Name.allCases.map(\.rawValue) + SlackCall.Name.allCases.map(\.rawValue)
        #expect(Set(listed) == Set(known))
        #expect(listed.count == known.count)
    }

    // Each example in the specs that gets an answer calls a call its capability lists, with arg
    // keys that call takes. The ones that show a refusal can use a name or a key nothing takes.
    @Test func eachAnsweredExampleFitsItsCapability() {
        let capabilities = HostInventory.current.capabilities
        let answered = CapabilityExamples.all.filter {
            if case .answer = $0.outcome { true } else { false }
        }
        #expect(answered.count >= 10)
        for example in answered {
            let calls = capabilities[example.capability]?.calls
            let keys = calls?[example.call]
            #expect(keys != nil, "\(example.capability): \(example.call)")
            guard let keys, case .object(let args) = example.args else { continue }
            #expect(Set(args.keys).isSubset(of: keys), "\(example.call): \(args.keys.sorted())")
        }
    }
}
