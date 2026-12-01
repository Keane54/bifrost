import Foundation
import Testing

@testable import Heimdall

// bifrost-module.json, as Load reads it.

private func parse(_ json: String) -> Result<ModuleManifest, ManifestRefusal> {
    ModuleManifest.parse(Data(json.utf8))
}

// A manifest that passes, with some of its keys swapped for other JSON, or left out for nil.
private func manifest(_ changes: [String: String?] = [:]) -> String {
    var fields = [
        "id": #""finder""#, "name": #""Finder""#, "framework": "1",
        "panels": #"[{"id":"main","title":"Finder"}]"#,
    ]
    for (key, value) in changes { fields[key] = value }
    let pairs = fields.sorted { $0.key < $1.key }.map { #""\#($0.key)":\#($0.value)"# }
    return "{" + pairs.joined(separator: ",") + "}"
}

private func quoted(_ text: String) -> String { "\"\(text)\"" }

private func panels(_ count: Int) -> String {
    "[" + (0..<count).map { #"{"id":"p\#($0)","title":"Panel"}"# }.joined(separator: ",") + "]"
}

@Suite("Module manifest")
struct ManifestTests {
    // Keys 1A doesn't read, the version included, are ignored.
    @Test func aValidManifestParses() {
        let json = #"""
            {"framework":1,"id":"opportunity-finder","name":"Opportunity finder",
            "panels":[{"id":"main","title":"Opportunities"},{"id":"side-2","title":"Settings"}],
            "version":"0.1.0","permissions":{"slack":["read"]}}
            """#
        let expected = ModuleManifest(
            id: "opportunity-finder", name: "Opportunity finder", framework: 1,
            panels: [
                ModulePanel(id: "main", title: "Opportunities"),
                ModulePanel(id: "side-2", title: "Settings"),
            ])
        #expect(parse(json) == .success(expected))
    }

    @Test func eachBadManifestIsRefused() {
        let long = String(repeating: "a", count: 41)
        let rows: [(String, String, ManifestRefusal)] = [
            ("not JSON", "{", .notJSON),
            ("not an object", "[1]", .notJSON),
            ("id A", manifest(["id": quoted("A")]), .badID),
            ("id a", manifest(["id": quoted("a")]), .badID),
            ("id of 41 characters", manifest(["id": quoted(long)]), .badID),
            ("id 1ab", manifest(["id": quoted("1ab")]), .badID),
            ("empty name", manifest(["name": quoted("")]), .badName),
            ("name of 41 characters", manifest(["name": quoted(long)]), .badName),
            ("name with U+202E", manifest(["name": #""Fin\u202Eder""#]), .badName),
            ("no panels", manifest(["panels": "[]"]), .badPanels),
            ("nine panels", manifest(["panels": panels(9)]), .badPanels),
            ("bad panel id", manifest(["panels": #"[{"id":"Main","title":"A"}]"#]), .badPanels),
            (
                "duplicate panel id",
                manifest(["panels": #"[{"id":"main","title":"A"},{"id":"main","title":"B"}]"#]),
                .badPanels
            ),
            (
                "title of 41 characters",
                manifest(["panels": #"[{"id":"main","title":"\#(long)"}]"#]), .badPanels
            ),
            ("framework 2", manifest(["framework": "2"]), .newerFramework),
            ("framework 0", manifest(["framework": "0"]), .olderFramework),
            ("no framework", manifest(["framework": nil]), .olderFramework),
            ("framework 1.5", manifest(["framework": "1.5"]), .olderFramework),
            ("framework as text", manifest(["framework": quoted("1")]), .olderFramework),
            ("no id", manifest(["id": nil]), .badID),
            ("no name", manifest(["name": nil]), .badName),
            ("no panels key", manifest(["panels": nil]), .badPanels),
        ]
        for (label, json, refusal) in rows {
            #expect(parse(json) == .failure(refusal), "\(label)")
        }
    }

    // The longest of each still passes, and the module that the host check loads does too.
    @Test func theLimitsThemselvesPass() {
        let id = "a" + String(repeating: "b", count: 39)
        let name = String(repeating: "n", count: 40)
        let json = manifest(["id": quoted(id), "name": quoted(name), "panels": panels(8)])
        #expect((try? parse(json).get())?.panels.count == 8)
        let hostCheck = #"""
            {"framework":1,"id":"host-check","name":"Host check",
            "panels":[{"id":"main","title":"Host check"}],"version":"0.1.0"}
            """#
        #expect((try? parse(hostCheck).get())?.id == "host-check")
    }

    @Test func theRefusalTextsAreTheDrafts() {
        #expect(ManifestRefusal.notJSON.text == "bifrost-module.json isn't valid JSON.")
        #expect(
            ManifestRefusal.badID.text
                == "bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and "
                + "hyphens, starting with a letter.")
        #expect(
            ManifestRefusal.badName.text
                == "bifrost-module.json needs a name of 1 to 40 characters, with no hidden "
                + "characters.")
        #expect(
            ManifestRefusal.badPanels.text
                == "bifrost-module.json needs one to eight panels, each with its own id of 1 to "
                + "30 lower-case letters, digits and hyphens, and a title of 1 to 40 characters.")
        #expect(
            ManifestRefusal.newerFramework.text == "This module needs a newer version of Bifrost.")
        #expect(
            ManifestRefusal.olderFramework.text
                == "This module was built for an older version of Bifrost.")
    }
}
