import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The cases of manifest-requires-cases.json, which manifest.test.ts, the compiler, Eir and the
// harness read too, so a permission list and a whole manifest mean the same on both sides. A row's
// refusal and shown are the host's answer. sdk is there only where the build's own differs, which
// is an unknown optional permission, and nothing here reads it.
enum ManifestCases {
    struct Unreadable: Error {
        let what: String
    }

    static func rows(_ name: String) throws -> [[String: WireValue]] {
        guard case .array(let rows)? = try table()[name], !rows.isEmpty else {
            throw Unreadable(what: name)
        }
        return try rows.map { row in
            guard case .object(let fields) = row else { throw Unreadable(what: name) }
            return fields
        }
    }

    static func table() throws -> [String: WireValue] {
        let file = try Repo.root()
            .appending(path: "modules/framework/test/fixtures/manifest-requires-cases.json")
        guard
            case .object(let table) = try JSONDecoder().decode(
                WireValue.self, from: Data(contentsOf: file))
        else { throw Unreadable(what: "the table") }
        return table
    }

    static func text(_ value: WireValue?, _ what: String) throws -> String {
        guard case .string(let text)? = value else { throw Unreadable(what: what) }
        return text
    }

    static func texts(_ value: WireValue?) throws -> [String] {
        guard case .array(let list)? = value else { return [] }
        return try list.map { try text($0, "a list of texts") }
    }

    // The refusal a row names, nil for none, with shown as the id or path in it.
    static func refusal(_ row: [String: WireValue]) throws -> ManifestRefusal? {
        guard let value = row["refusal"] else { throw Unreadable(what: "refusal") }
        if value == .null { return nil }
        let name = try text(value, "refusal")
        switch name {
        case "badID": return .badID
        case "badName": return .badName
        case "badPanels": return .badPanels
        case "badIcon": return .badIcon
        case "badPermissions": return .badPermissions
        case "badHosts": return .badHosts
        case "badSuggests": return .badSuggests
        case "tooManyRequires": return .tooManyRequires
        case "badVersion": return .badVersion
        case "badCodeHash": return .badCodeHash
        case "unknownPermission": return .unknownPermission(try text(row["shown"], "shown"))
        case "unknownKey": return .unknownKey(try text(row["shown"], "shown"))
        default: throw Unreadable(what: name)
        }
    }
}

// One list of permissions and what a manifest with it reads as.
struct PermissionCase: Sendable, CustomTestStringConvertible {
    let name: String
    let permissions: WireValue
    let refusal: ManifestRefusal?
    // The known ids and the unknown ones, each with ? after an optional one.
    let known: [String]
    let unknown: [String]

    var testDescription: String { name }

    static func all() throws -> [PermissionCase] {
        try ManifestCases.rows("permissionCases").map { row in
            guard let permissions = row["permissions"] else {
                throw ManifestCases.Unreadable(what: "permissions")
            }
            return PermissionCase(
                name: try ManifestCases.text(row["name"], "name"), permissions: permissions,
                refusal: try ManifestCases.refusal(row),
                known: try ManifestCases.texts(row["known"]),
                unknown: try ManifestCases.texts(row["unknown"]))
        }
    }

    // MARK: For the tests that write their own

    static func entry(_ id: String, _ more: String = "") -> String {
        #"{"id":"\#(id)","reason":"To help."\#(more)}"#
    }

    static let optional = #","optional":true"#
}

// One whole manifest and what it comes to on this build.
struct ReadingCase: Sendable, CustomTestStringConvertible {
    enum Reads: String, Sendable { case taken, incompatible, refused }

    let name: String
    let manifest: Data
    let reads: Reads
    // What parse refuses it for, as a manifest only a later Bifrost can read in full has one too.
    let refusal: ManifestRefusal?
    // The Event log's line for an incompatible one.
    let logLine: String

    var testDescription: String { name }

    static func all() throws -> [ReadingCase] {
        guard case .object(let base)? = try ManifestCases.table()["readingBase"] else {
            throw ManifestCases.Unreadable(what: "readingBase")
        }
        return try ManifestCases.rows("readingCases").map { row in
            guard case .object(let fields)? = row["fields"],
                let reads = Reads(rawValue: try ManifestCases.text(row["reads"], "reads"))
            else { throw ManifestCases.Unreadable(what: "fields or reads") }
            let whole = WireValue.object(base.merging(fields) { _, new in new })
            return ReadingCase(
                name: try ManifestCases.text(row["name"], "name"),
                manifest: try JSONEncoder().encode(whole), reads: reads,
                refusal: try ManifestCases.refusal(row),
                logLine: try ManifestCases.texts(row["logLine"]).joined())
        }
    }
}
