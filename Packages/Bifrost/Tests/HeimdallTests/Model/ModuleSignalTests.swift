import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What Swift sends a module for each signal, held to the shapes the specs give the SDK, so a name
// or a value can't change on one side alone.
@Suite("Module signals")
struct ModuleSignalTests {
    // Every signal, and each of the values its fields can have.
    static let sent: [ModuleSignal] = [
        .refresh, .panels([]), .panels(["main", "side"]), .focus("main"),
        .update(slack: ["C0123ABCD"], connection: false, chosen: false),
        .update(slack: ["C0123ABCD", "C0456EFGH"], connection: true, chosen: false),
        .update(slack: [], connection: false, chosen: true),
        .update(slack: ["C0123ABCD"], connection: true, chosen: true),
    ]

    // Each signal's shape, from whichever spec has it. The generator holds a name to one spec.
    static func shapes() throws -> [String: WireValue] {
        let folder = try Repo.root().appending(path: "modules/protocol/capabilities")
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)
        var shapes: [String: WireValue] = [:]
        for file in files where file.pathExtension == "json" {
            guard
                case .object(let spec) = try JSONDecoder().decode(
                    WireValue.self, from: Data(contentsOf: file)),
                case .object(let signals) = spec["signals"] ?? .object([:])
            else { throw ManifestCases.Unreadable(what: "\(file.lastPathComponent)'s signals") }
            shapes.merge(signals) { first, _ in first }
        }
        guard !shapes.isEmpty else { throw ManifestCases.Unreadable(what: "the specs' signals") }
        return shapes
    }

    @Test(arguments: sent)
    func eachSignalHasItsSpecsShape(_ signal: ModuleSignal) throws {
        let shape = try #require(try Self.shapes()[signal.name], "no spec has \(signal.name)")
        #expect(Self.fits(signal.value, shape), "\(signal) sends \(signal.value)")
    }

    // Every signal and every field the specs list is one Swift sends.
    @Test func theSpecsListNothingSwiftDoesntSend() throws {
        let shapes = try Self.shapes()
        expectEqual(Set(shapes.keys), Set(Self.sent.map(\.name)))
        for (name, shape) in shapes {
            guard case .object(let fields) = shape, fields["list"] == nil else { continue }
            var sent: Set<String> = []
            for signal in Self.sent where signal.name == name {
                if case .object(let value) = signal.value { sent.formUnion(value.keys) }
            }
            expectEqual(sent, Set(fields.keys), "\(name)")
        }
    }

    // The comparison itself tells a wrong value from a right one.
    @Test func aWrongValueDoesntFit() throws {
        let shapes = try Self.shapes()
        let wrong: [(String, WireValue)] = [
            ("refresh", .bool(true)), ("panels", .string("main")),
            ("panels", .array([.number(1)])), ("focus", .null),
            ("update", .object([:])), ("update", .object(["slack": .string("C0123ABCD")])),
            ("update", .object(["slack": .array([]), "chosen": .bool(false)])),
            ("update", .object(["slack": .array([]), "later": .bool(true)])),
        ]
        for (name, value) in wrong {
            #expect(!Self.fits(value, try #require(shapes[name])), "\(name) \(value)")
        }
    }

    // A spec's shapes: "null" and "string", {"list": shape}, {"only": value}, and an object of
    // fields, where one with "optional": true may be left out.
    static func fits(_ value: WireValue, _ shape: WireValue) -> Bool {
        switch shape {
        case .string("null"): return value == .null
        case .string("string"):
            if case .string = value { return true }
            return false
        case .object(let fields):
            if let item = fields["list"] {
                guard case .array(let list) = value else { return false }
                return list.allSatisfy { fits($0, item) }
            }
            if let only = fields["only"] { return value == only }
            guard case .object(let given) = value, Set(given.keys).isSubset(of: fields.keys)
            else { return false }
            return fields.allSatisfy { key, shape in
                if let value = given[key] { return fits(value, shape) }
                if case .object(let rules) = shape { return rules["optional"] == .bool(true) }
                return false
            }
        default: return false
        }
    }
}
