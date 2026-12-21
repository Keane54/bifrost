import Foundation
import Testing

@testable import Heimdall

// How a manifest that only a later SDK would write reads: what's malformed, what's incompatible
// and what's most likely a typo. The rows hold for the build's own check too, as far as it knows
// the ids, so they're written as JSON and can move to the case file both sides read.

struct ReadingCase: Sendable, CustomTestStringConvertible {
    // Something in a well-formed manifest that this Bifrost doesn't know.
    enum Strange: String, Sendable, CaseIterable {
        case key = "a top-level key"
        case panelKey = "a panel's key"
        case icon = "an icon"
        case model = "a model"
        case permissionKey = "a known permission's key"

        // What the manifest is refused for when nothing it requires is missing.
        var refusal: ManifestRefusal {
            switch self {
            case .key: .unknownKey("theme")
            case .panelKey: .unknownKey("panels[0].width")
            case .icon: .badIcon
            case .model: .badSuggests
            case .permissionKey: .unknownKey("permissions[0].scope")
            }
        }
    }

    let strange: Strange?
    let malformed: String?
    var testDescription: String { "\(strange?.rawValue ?? "nothing"), \(malformed ?? "whole")" }

    // One manifest with the strange part and one field replaced by something malformed.
    static func json(
        _ strange: Strange? = nil, replacing: [String: String] = [:], requires: String? = nil,
        entries: [String] = []
    ) -> Data {
        let panelExtra =
            switch strange {
            case .panelKey: #","width":2"#
            case .icon: #","icon":"hologram""#
            default: ""
            }
        let known =
            strange == .permissionKey
            ? [#"{"id":"notify","reason":"To help.","scope":"all"}"#] : []
        var fields = [
            "id": #""notes""#, "name": #""Notes""#, "framework": "1", "version": #""2.0.0""#,
            "panels": #"[{"id":"main","title":"Notes"\#(panelExtra)}]"#,
            "permissions": "[" + (known + entries).joined(separator: ",") + "]",
        ]
        if strange == .key { fields["theme"] = #""dark""# }
        if strange == .model { fields["suggests"] = #"{"model":"sonata"}"# }
        if let requires { fields["requires"] = requires }
        for (key, value) in replacing { fields[key] = value }
        let body = fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }
        return Data("{\(body.joined(separator: ","))}".utf8)
    }

    // One value of each field that no version of Bifrost would take.
    static let malformed: [(name: String, field: String, value: String)] = [
        ("a bad id", "id", #""No""#), ("a blank name", "name", #"" ""#),
        ("no panels", "panels", "[]"),
        ("an icon that's a number", "panels", #"[{"id":"main","title":"Notes","icon":1}]"#),
        ("a permission with no reason", "permissions", #"[{"id":"calendar-read"}]"#),
        ("a permission's bad id", "permissions", #"[{"id":"Calendar","reason":"To help."}]"#),
        ("optional false", "permissions", #"[{"id":"x","reason":"To help.","optional":false}]"#),
        ("an empty model", "suggests", #"{"model":""}"#),
        ("a daily cap of 0", "suggests", #"{"dailyCap":0}"#),
        ("a version of one part", "version", #""2""#),
        ("a short code hash", "codeSha256", #""abc""#),
    ]
}

@Suite("Reading a later manifest")
struct ManifestReadingTests {
    private static let calendar = #"{"id":"calendar-read","reason":"Shows today's meetings."}"#

    // Each thing Bifrost doesn't know leaves the manifest readable, and the parse still names it
    // as it always has.
    @Test(arguments: ReadingCase.Strange.allCases)
    func whatOnlyALaterSDKWritesStillReads(_ strange: ReadingCase.Strange) throws {
        let data = ReadingCase.json(strange, requires: laterRequires, entries: [Self.calendar])
        guard case .later(let later) = try ModuleManifest.read(data).get() else {
            Issue.record("It read as a manifest this Bifrost knows all of")
            return
        }
        #expect(later.id == "notes" && later.version.text == "2.0.0")
        #expect(later.requires == ["slack": 2] && later.codeSha256 == nil)
        #expect(later.requiredUnknown == ["calendar-read"])
        // The model comes after the permissions, so the unknown one is what's named first.
        let first = strange == .model ? .unknownPermission("calendar-read") : strange.refusal
        #expect(later.first == first)
        #expect(ModuleManifest.parse(data) == .failure(first))
    }

    // An unknown permission on its own leaves the whole manifest readable, required or not.
    @Test func anUnknownPermissionReadsAsAManifest() throws {
        let data = ReadingCase.json(entries: [Self.calendar])
        guard case .manifest(let manifest) = try ModuleManifest.read(data).get() else {
            Issue.record("It didn't read as a manifest")
            return
        }
        #expect(manifest.requiredUnknown == ["calendar-read"])
        #expect(ModuleManifest.parse(data) == .failure(.unknownPermission("calendar-read")))
        let found = HostInventory.current.incompatibility(of: manifest)
        #expect(found?.unmet == [] && found?.permissions == ["calendar-read"])
    }

    // A broken manifest never reads as incompatible, whatever it requires and whatever else in it
    // Bifrost doesn't know.
    @Test func malformedBeatsIncompatible() {
        for row in ReadingCase.malformed {
            let bad = [row.field: row.value]
            let plain = ModuleManifest.read(ReadingCase.json(replacing: bad))
            guard case .failure(let refusal) = plain else {
                Issue.record("\(row.name) was taken")
                continue
            }
            let unmet = ReadingCase.json(replacing: bad, requires: laterRequires)
            #expect(ModuleManifest.read(unmet) == .failure(refusal), "\(row.name)")
            let strange = ReadingCase.json(.key, replacing: bad, requires: laterRequires)
            #expect(
                ModuleManifest.read(strange) == .failure(.unknownKey("theme")), "\(row.name)")
        }
    }

    // A new key, icon or model with a requirement this build can't meet is from a later SDK, so
    // the module is incompatible, with what it needs for the Event log.
    @Test(arguments: ReadingCase.Strange.allCases)
    func aNewKeyWithAnUnmetRequireIsIncompatible(_ strange: ReadingCase.Strange) throws {
        let data = ReadingCase.json(strange, requires: laterRequires)
        guard case .later(let later) = try ModuleManifest.read(data).get() else {
            Issue.record("It read as a manifest this Bifrost knows all of")
            return
        }
        guard case .needsNewerBifrost(let found) = HostInventory.current.refusal(of: later) else {
            Issue.record("It wasn't incompatible")
            return
        }
        #expect(found.logLine == "notes 2.0.0 incompatible. Requires slack@2 (available: 1).")
        #expect(found.permissions.isEmpty)
    }

    // With everything it requires met there's nothing later about it, so it's named as it is
    // today.
    @Test(arguments: ReadingCase.Strange.allCases)
    func aStrangeKeyWithRequiresMetIsATypo(_ strange: ReadingCase.Strange) throws {
        for requires in [nil, #"{"slack":1}"#] {
            let data = ReadingCase.json(strange, requires: requires)
            guard case .later(let later) = try ModuleManifest.read(data).get() else {
                Issue.record("It read as a manifest this Bifrost knows all of")
                continue
            }
            #expect(HostInventory.current.refusal(of: later) == .manifest(strange.refusal))
        }
    }

    // The Event log names each permission after what the module requires, while the row's own text
    // stays the one the user approved.
    @Test func theLogLineNamesThePermissionsToo() throws {
        let entries = [Self.calendar, #"{"id":"contacts","reason":"To greet people."}"#]
        let both = ReadingCase.json(requires: laterRequires, entries: entries)
        let alone = ReadingCase.json(entries: entries)
        let lines = try [both, alone].map { data in
            guard case .manifest(let manifest) = try ModuleManifest.read(data).get() else {
                return ""
            }
            let found = HostInventory.current.incompatibility(of: manifest)
            #expect(found?.text == "Incompatible with this version of Bifrost.")
            return found?.logLine ?? ""
        }
        let asks = "Asks for calendar-read (unavailable), contacts (unavailable)."
        #expect(
            lines == [
                "notes 2.0.0 incompatible. Requires slack@2 (available: 1). \(asks)",
                "notes 2.0.0 incompatible. \(asks)",
            ])
    }
}
