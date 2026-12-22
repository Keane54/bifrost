import BifrostFoundation
import Foundation
import Testing

@testable import Heimdall

// The files under Modules as a test writes them by hand, in the form Bifrost itself writes, so a
// save that changes nothing can be held to the same bytes.
enum StoreText {
    static let installed = "installed.json"
    static let dev = "dev-modules.json"
    static let grants = "heimdall.json"

    static func url(_ name: String, in support: URL) -> URL {
        support.appending(path: "Modules/\(name)")
    }

    static func write(_ value: JSONValue, as name: String, in support: URL) throws {
        let file = url(name, in: support)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONFile.write(JSONFile.encode(value), to: file)
    }

    // The records of heimdall.json, each as JSON text, with a stamp for every module, as each has
    // once what it's allowed is saved, or only for the ones given.
    static func writeGrants(
        _ records: [String: String], in support: URL, stamped: [String]? = nil
    ) throws {
        let modules = try records.mapValues { try json($0) }
        try write(["version": 1, "modules": .object(modules)], as: grants, in: support)
        try stamp(stamped ?? Array(records.keys), in: support)
    }

    static func stamp(_ ids: [String], in support: URL) throws {
        for id in ids { try GrantStamps(support: support).make(id) }
    }

    static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    static func json(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    static func read(_ name: String, in support: URL) throws -> JSONValue {
        let data = try Data(contentsOf: url(name, in: support))
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    // The entries of the list or the records of the file, as they are on disk.
    static func entries(_ name: String, in support: URL) throws -> [JSONValue] {
        try #require(read(name, in: support).object?["modules"]?.array)
    }

    static func record(_ id: String, in support: URL) throws -> JSONValue? {
        try read(grants, in: support).object?["modules"]?.object?[id]
    }
}

extension JSONValue {
    // The value with one more field at the path of keys, or with the field changed.
    func setting(_ path: [String], to value: JSONValue) -> JSONValue {
        guard let key = path.first else { return value }
        var fields = object ?? [:]
        fields[key] = (fields[key] ?? .object([:])).setting(Array(path.dropFirst()), to: value)
        return .object(fields)
    }
}
