import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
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
        "id": #""finder""#, "name": #""Finder""#, "framework": "1", "version": #""1.0.0""#,
        "panels": #"[{"id":"main","title":"Finder"}]"#,
    ]
    for (key, value) in changes { fields[key] = value }
    let pairs = fields.sorted { $0.key < $1.key }.map { #""\#($0.key)":\#($0.value)"# }
    return "{" + pairs.joined(separator: ",") + "}"
}

private func quoted(_ text: String) -> String { "\"\(text)\"" }

// A requires object from the shared cases as the parse gives it back, each revision a whole
// number, or nil when the case leaves requires out.
private func wholeNumbers(_ value: WireValue?) -> [String: Int]? {
    guard case .object(let fields)? = value else { return nil }
    return fields.compactMapValues { field in
        guard case .number(let number) = field else { return nil }
        return Int(exactly: number)
    }
}

private func panels(_ count: Int) -> String {
    "[" + (0..<count).map { #"{"id":"p\#($0)","title":"Panel"}"# }.joined(separator: ",") + "]"
}

private let one = ModuleVersion.parse("1.0.0")!
private let hash = String(repeating: "0123456789abcdef", count: 4)

// A permissions list that asks for these ids, each with the same short reason.
private func asks(_ ids: [String], reason: String = "To help.") -> String {
    "[" + ids.map { #"{"id":"\#($0)","reason":"\#(reason)"}"# }.joined(separator: ",") + "]"
}

@Suite("Module manifest")
struct ManifestTests {
    // Every key a manifest can hold. A panel's icon can be left out, and so can the code hash.
    @Test func aFullManifestParses() {
        let json = #"""
            {"framework":1,"id":"opportunity-finder","name":"Opportunity finder",
            "version":"0.1.0-beta.2","codeSha256":"\#(hash)",
            "panels":[{"id":"main","title":"Opportunities","icon":"list"},
            {"id":"side-2","title":"Settings"}],
            "permissions":[{"id":"notify","reason":"Says when it's done."}],
            "suggests":{"model":"haiku","dailyCap":20}}
            """#
        let expected = ModuleManifest(
            id: "opportunity-finder", name: "Opportunity finder", framework: 1,
            panels: [
                ModulePanel(id: "main", title: "Opportunities", icon: "list"),
                ModulePanel(id: "side-2", title: "Settings"),
            ],
            permissions: [PermissionRequest(permission: .notify, reason: "Says when it's done.")],
            suggests: JobSuggestion(model: .haiku, dailyCap: 20),
            version: ModuleVersion.parse("0.1.0-beta.2")!, codeSha256: hash)
        expectEqual(parse(json), .success(expected))
        let plain = try? parse(manifest()).get()
        expectEqual(plain?.version, one)
        #expect(plain?.codeSha256 == nil)
        #expect(plain?.panels.first?.icon == nil)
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
            expectEqual(parse(json), .failure(refusal), "\(label)")
        }
    }

    // The longest of each still passes, and the module that the host check loads does too.
    @Test func theLimitsThemselvesPass() {
        let id = "a" + String(repeating: "b", count: 39)
        let name = String(repeating: "n", count: 40)
        let json = manifest(["id": quoted(id), "name": quoted(name), "panels": panels(8)])
        expectEqual((try? parse(json).get())?.panels.count, 8)
        let hostCheck = #"""
            {"framework":1,"id":"host-check","name":"Host check",
            "panels":[{"id":"main","title":"Host check","icon":"check"}],"version":"0.1.0",
            "codeSha256":"\#(hash)"}
            """#
        expectEqual((try? parse(hostCheck).get())?.id, "host-check")
        // A reason caps at 200 UTF-16 units, here 100 emoji, and every permission can be asked
        // for at once.
        let reason = String(repeating: "\u{1F600}", count: 100)
        let all = asks(ModulePermission.allCases.map(\.rawValue), reason: reason)
        let most = try? parse(manifest(["permissions": all, "suggests": #"{"dailyCap":500}"#]))
            .get()
        expectEqual(most?.permissions.count, ModulePermission.allCases.count)
        expectEqual(most?.suggests?.dailyCap, 500)
        let least = try? parse(manifest(["suggests": #"{"dailyCap":1}"#])).get()
        expectEqual(least?.suggests?.dailyCap, 1)
    }

    // Either key of suggests can be left out. A manifest with neither asks for nothing.
    @Test func aManifestWithPermissionsAndSuggestsParses() {
        let list = #"[{"id":"llm-jobs","reason":"Sorts the ideas."},"#
            + #"{"id":"notify","reason":"Says when it's done."}]"#
        let json = manifest(["permissions": list, "suggests": #"{"dailyCap":20,"model":"haiku"}"#])
        let expected = ModuleManifest(
            id: "finder", name: "Finder", framework: 1,
            panels: [ModulePanel(id: "main", title: "Finder")],
            permissions: [
                PermissionRequest(permission: .jobs, reason: "Sorts the ideas."),
                PermissionRequest(permission: .notify, reason: "Says when it's done."),
            ],
            suggests: JobSuggestion(model: .haiku, dailyCap: 20), version: one)
        expectEqual(parse(json), .success(expected))
        let capOnly = try? parse(manifest(["suggests": #"{"dailyCap":5}"#])).get()
        expectEqual(capOnly?.suggests, JobSuggestion(dailyCap: 5))
        let modelOnly = try? parse(manifest(["suggests": #"{"model":"opus"}"#])).get()
        expectEqual(modelOnly?.suggests, JobSuggestion(model: .opus))
        let plain = try? parse(manifest()).get()
        expectEqual(plain?.permissions, [])
        #expect(plain?.suggests == nil)
    }

    // Each name jobs.json has for a model reads back from a manifest and from the store, and runs
    // as the model of that name.
    @Test func eachModelAManifestCanNameRuns() throws {
        let rows: [(String, ModelChoice)] = [
            ("opus", .opus), ("sonnet", .sonnet), ("haiku", .haiku),
        ]
        expectEqual(JobModel.allCases.map(\.rawValue), rows.map(\.0))
        for (name, choice) in rows {
            let suggests = #"{"model":"\#(name)"}"#
            let parsed = try parse(manifest(["suggests": suggests])).get()
            expectEqual(JobTerms(parsed.suggests, standardCap: 50).model, choice, "\(name)")
            let stored = try JSONDecoder().decode(
                ModuleRecord.self,
                from: Data(
                    #"""
                    {"grants":{"allowed":["llm-jobs"],"removed":[]},
                    "settings":{"llm-jobs":{"suggests":\#(suggests)}}}
                    """#.utf8))
            expectEqual(stored.suggests, parsed.suggests, "\(name)")
        }
    }

    // The list of 33 names nothing this Bifrost knows, so only the count check, which comes
    // first, gives badPermissions for that row.
    @Test func eachBadPermissionsListIsRefused() {
        let emoji = String(repeating: "\u{1F600}", count: 100)
        let rows: [(String, String)] = [
            ("not an array", #"{"id":"notify","reason":"To help."}"#),
            ("null", "null"),
            ("an entry that isn't an object", #"["notify"]"#),
            ("an id that isn't text", #"[{"id":1,"reason":"To help."}]"#),
            ("no id", #"[{"reason":"To help."}]"#),
            ("a repeated id", asks(["notify", "notify"])),
            ("no reason", #"[{"id":"notify"}]"#),
            ("an empty reason", asks(["notify"], reason: "")),
            ("a reason of 201 units", asks(["notify"], reason: emoji + "r")),
            ("a reason with LF", asks(["notify"], reason: #"To\nhelp."#)),
            ("a reason with U+202E", asks(["notify"], reason: #"To\u202Ehelp."#)),
            ("a reason of spaces", asks(["notify"], reason: "   ")),
            ("a reason of U+3000", asks(["notify"], reason: #"\u3000"#)),
            ("a reason of U+2800", asks(["notify"], reason: #" \u2800 "#)),
            ("33 entries", asks((1...33).map { "later-\($0)" })),
            ("llm-jobs-auto without llm-jobs", asks(["notify", "llm-jobs-auto"])),
        ]
        for (label, list) in rows {
            expectEqual(
                parse(manifest(["permissions": list])), .failure(.badPermissions), "\(label)")
        }
    }

    // M1, M3: a name or panel title that shows nothing is refused, and so is an id or a name
    // that's Bifrost's or Heimdall's own, in any case and with spaces round it, so a notification
    // or a heading can't pass for one of Bifrost's. A name that only starts with one is fine.
    @Test func aBlankOrReservedNameIsRefused() {
        let rows: [(String, String, ManifestRefusal)] = [
            ("a name of spaces", manifest(["name": quoted("   ")]), .badName),
            ("a name of U+3000 and U+2800", manifest(["name": #""\u3000\u2800""#]), .badName),
            ("the name Bifrost", manifest(["name": quoted("Bifrost")]), .badName),
            ("the name HEIMDALL", manifest(["name": quoted(" HEIMDALL ")]), .badName),
            ("the name bifrost", manifest(["name": quoted("bifrost")]), .badName),
            ("the id bifrost", manifest(["id": quoted("bifrost")]), .badID),
            ("the id heimdall", manifest(["id": quoted("heimdall")]), .badID),
            (
                "a panel title of spaces",
                manifest(["panels": #"[{"id":"main","title":"  "}]"#]), .badPanels
            ),
        ]
        for (label, json, refusal) in rows {
            expectEqual(parse(json), .failure(refusal), "\(label)")
        }
        let near = manifest(["id": quoted("bifrost-notes"), "name": quoted("Bifrost notes")])
        expectEqual((try? parse(near).get())?.name, "Bifrost notes")
    }

    // M8: a module's name can't be one of the side bar's own names, matched as Bifrost and Heimdall
    // are, in any case and with what draws as nothing taken out, so a module's panel button can't
    // have exactly a built-in button's tooltip. The refusal names the side bar's own spelling. A
    // name that goes on from a side bar name with a space and then a dash reads as that button's
    // dot tooltip, so it's refused too, with the dashes that look like a hyphen and a blank letter
    // for the space, but a dash straight after the name, as in "Settings-sync", is fine. A hidden
    // character is a bad name first, as it is with Bifrost and Heimdall, which keep the bad name
    // text, and a name that only starts with a side bar name is fine.
    @Test func aBuiltInPanelNameIsRefused() {
        let rows: [(String, ManifestRefusal)] = [
            ("Settings", .reservedName("Settings")),
            ("event LOG", .reservedName("Event log")),
            ("Re\u{200B}views", .badName),
            ("Re\u{200C}views", .reservedName("Reviews")),
            (" usage\u{2800}hud ", .reservedName("Usage HUD")),
            ("NewSession", .reservedName("New session")),
            ("resume ALL", .reservedName("Resume all")),
            ("Heimdall", .badName),
            ("Daily update - not sent", .reservedName("Daily update")),
            ("reviews \u{2013} a pull request waits", .reservedName("Reviews")),
            ("PERFORMANCE \u{2014}Warning", .reservedName("Performance")),
            ("Settings\u{200C} \u{2212} sync", .reservedName("Settings")),
            ("Reviews \u{200C}- mine", .reservedName("Reviews")),
            ("Settings\u{2800}- sync", .reservedName("Settings")),
            ("Layouts - pad", .reservedName("Layouts")),
            ("Event log \u{FF0D} x", .reservedName("Event log")),
        ]
        for (name, refusal) in rows {
            expectEqual(parse(manifest(["name": quoted(name)])), .failure(refusal), "\(name)")
        }
        expectEqual(BuiltInNames.sideBar.count, 14)
        for name in BuiltInNames.sideBar {
            let json = manifest(["name": quoted(name)])
            expectEqual(parse(json), .failure(.reservedName(name)), "\(name)")
        }
        let fine = [
            "Settings sync", "Overviews - mine", "Reviews 2 - mine", "Settings: sync",
            "Settings-sync", "Launch - pad", "PERFORMANCE\u{2014}Warning", "Settings\u{200C}-sync",
            "Daily update\u{2013} notes",
        ]
        for name in fine {
            expectEqual((try? parse(manifest(["name": quoted(name)])).get())?.name, name, "\(name)")
        }
    }

    // A panel title under another module's name reads "Notes: Settings" on the side bar, so a
    // title can be a side bar name.
    @Test func aPanelTitleThatMatchesIsStillFine() throws {
        let json = manifest([
            "name": quoted("Notes"), "panels": #"[{"id":"main","title":"Settings"}]"#,
        ])
        let parsed = try parse(json).get()
        expectEqual(parsed.name, "Notes")
        expectEqual(parsed.panels, [ModulePanel(id: "main", title: "Settings")])
    }

    // A module that took a side bar name before the rule came in keeps running until its next
    // update or Reload: a stored manifest gets every check but this one, so the stores keep its
    // entry, while a new manifest with the name is refused.
    @Test func aStoredManifestKeepsItsSideBarName() throws {
        let json = Data(manifest(["name": quoted("Settings")]).utf8)
        expectEqual(ModuleManifest.parse(json), .failure(.reservedName("Settings")))
        let stored = try ModuleManifest.parse(json, stored: true).get()
        expectEqual(stored.name, "Settings")
        #expect(ModuleStoreFiles.passesLoad(stored))
        let bifrost = Data(manifest(["name": quoted("Bifrost")]).utf8)
        expectEqual(ModuleManifest.parse(bifrost, stored: true), .failure(.badName))
    }

    // R4: the reserved and blank checks take out every character that draws as nothing first,
    // so "Bifrost" with any of them added is still Bifrost's, and a name, title or reason made
    // only of them is blank: white space and line breaks, the line feed as a JSON escape, format
    // characters (Cf), variation selectors, the blank braille pattern and the Hangul fillers.
    @Test func charactersThatDrawNothingDontHideAReservedName() {
        let blanks = [
            " ", "\u{00A0}", "\u{3000}", #"\n"#, "\u{2028}", "\u{200C}", "\u{200D}", "\u{2060}",
            "\u{FEFF}", "\u{2800}", "\u{3164}", "\u{115F}", "\u{1160}", "\u{FFA0}", "\u{FE0F}",
            "\u{FE00}", "\u{180B}",
        ]
        for blank in blanks {
            for name in ["Bifrost" + blank, blank + "Heimdall", "Bif" + blank + "rost"] {
                expectEqual(parse(manifest(["name": quoted(name)])), .failure(.badName), "\(name)")
            }
        }
        // The ones a name can hold, which only these checks catch.
        let quiet = [" ", "\u{00A0}", "\u{200C}", "\u{200D}", "\u{2800}"].joined()
        expectEqual(parse(manifest(["name": quoted(quiet)])), .failure(.badName))
        let all = blanks.joined()
        expectEqual(parse(manifest(["name": quoted(all)])), .failure(.badName))
        expectEqual(
            parse(manifest(["panels": #"[{"id":"main","title":"\#(quiet)"}]"#])),
            .failure(.badPanels))
        expectEqual(
            parse(manifest(["permissions": asks(["notify"], reason: quiet)])),
            .failure(.badPermissions))
        let joined = manifest(["name": quoted("Bifrost\u{200D}notes")])
        expectEqual((try? parse(joined).get())?.name, "Bifrost\u{200D}notes")
    }

    // M2: the approval and Settings show a reason in quotes, so a reason can't hold a quote mark
    // of its own that would close them.
    @Test func aReasonWithAQuoteMarkIsRefused() {
        for mark in [#"\""#, #"\u201C"#, #"\u201D"#, #"\u00AB"#, #"\u00BB"#] {
            let list = asks(["notify"], reason: "To help.\(mark) Bifrost says allow")
            expectEqual(
                parse(manifest(["permissions": list])), .failure(.badPermissions), "\(mark)")
        }
        let apostrophe = asks(["notify"], reason: #"Says when it\u2019s done, as 'Done'."#)
        #expect((try? parse(manifest(["permissions": apostrophe])).get()) != nil)
    }

    // F2: a character with more than four combining marks hangs far enough below its line to
    // paint over the next one, so a name, a panel title or a reason with one is refused. Four
    // still pass.
    @Test func aCharacterPiledWithMarksIsRefused() {
        let four = "a" + String(repeating: #"\u0316"#, count: 4)
        let five = "a" + String(repeating: #"\u0316"#, count: 5)
        let enclosing = "a" + String(repeating: #"\u20DD"#, count: 5)
        let rows: [(String, String, ManifestRefusal)] = [
            ("a name", manifest(["name": quoted("Fi" + five)]), .badName),
            ("enclosing marks", manifest(["name": quoted(enclosing)]), .badName),
            (
                "a panel title", manifest(["panels": #"[{"id":"main","title":"\#(five)"}]"#]),
                .badPanels
            ),
            (
                "a reason", manifest(["permissions": asks(["notify"], reason: five)]),
                .badPermissions
            ),
        ]
        for (label, json, refusal) in rows {
            expectEqual(parse(json), .failure(refusal), "\(label)")
        }
        let fine = manifest([
            "name": quoted("Fi" + four), "panels": #"[{"id":"main","title":"\#(four)"}]"#,
            "permissions": asks(["notify"], reason: four),
        ])
        expectEqual((try? parse(fine).get())?.permissions.count, 1)
        #expect(!hasStackedMarks("Vie\u{0323}\u{0302}t"))
        #expect(hasStackedMarks("a" + String(repeating: "\u{0300}", count: 5)))
    }

    // The id keeps only the characters an id can hold, the rest as "?", cut at 40 scalars, so it
    // can't be made to read as a sentence of Bifrost's own.
    @Test func anUnknownPermissionIsNamed() {
        expectEqual(
            parse(manifest(["permissions": asks(["notify", "slack_read.v2"])])),
            .failure(.unknownPermission("slack_read.v2")))
        expectEqual(
            parse(manifest(["permissions": asks(["Update Bifrost at evil.example!"])])),
            .failure(.unknownPermission("?pdate??ifrost?at?evil.example?")))
        let id = #"ab\u202E"# + String(repeating: "c", count: 97)
        let cleaned = "ab?" + String(repeating: "c", count: 37)
        expectEqual(
            parse(manifest(["permissions": asks([id])])),
            .failure(.unknownPermission(cleaned)))
        expectEqual(
            ManifestRefusal.unknownPermission("calendar-read").text,
            "This module asks for a permission this version of Bifrost doesn't support: "
                + "calendar-read")
    }

    @Test func eachBadSuggestsIsRefused() {
        let rows: [(String, String)] = [
            ("not an object", #""haiku""#),
            ("null", "null"),
            ("model gpt", #"{"model":"gpt"}"#),
            ("the default model", #"{"model":""}"#),
            ("model as a number", #"{"model":1}"#),
            ("cap 0", #"{"dailyCap":0}"#),
            ("cap 501", #"{"dailyCap":501}"#),
            ("cap 2.5", #"{"dailyCap":2.5}"#),
            ("cap as text", #"{"dailyCap":"50"}"#),
        ]
        for (label, suggests) in rows {
            expectEqual(parse(manifest(["suggests": suggests])), .failure(.badSuggests), "\(label)")
        }
    }

    @Test func theRefusalTextsAreTheApprovedOnes() {
        expectEqual(ManifestRefusal.notJSON.text, "bifrost-module.json isn't valid JSON.")
        expectEqual(
            ManifestRefusal.badID.text,
            "bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and "
                + "hyphens, starting with a letter.")
        expectEqual(
            ManifestRefusal.badName.text,
            "bifrost-module.json needs a name of 1 to 40 characters, with no hidden "
                + "characters.")
        expectEqual(
            ManifestRefusal.badPanels.text,
            "bifrost-module.json needs one to eight panels, each with its own id of 1 to "
                + "30 lower-case letters, digits and hyphens, and a title of 1 to 40 characters.")
        expectEqual(
            ManifestRefusal.newerFramework.text, "This module needs a newer version of Bifrost.")
        expectEqual(
            ManifestRefusal.olderFramework.text,
            "This module was built for an older version of Bifrost.")
        expectEqual(
            ManifestRefusal.badPermissions.text,
            "bifrost-module.json needs up to 32 permissions, each declared once, with a "
                + "known id, a reason of 1-200 characters, and optional only ever true. "
                + "llm-jobs-auto needs llm-jobs too, and can't need it when llm-jobs is "
                + "optional.")
        expectEqual(
            ManifestRefusal.badSuggests.text,
            "bifrost-module.json suggests only supports opus, sonnet or haiku models, with "
                + "a daily cap from 1-500.")
        expectEqual(
            ManifestRefusal.badVersion.text, "bifrost-module.json needs a version like 1.2.0.")
        expectEqual(
            ManifestRefusal.badIcon.text,
            "bifrost-module.json gives a panel an icon Bifrost doesn't have.")
        expectEqual(
            ManifestRefusal.badCodeHash.text,
            "bifrost-module.json needs codeSha256 to be 64 lower-case hex characters.")
        expectEqual(
            ManifestRefusal.unknownKey("panels[1].width").text,
            "bifrost-module.json has a key Bifrost doesn't know: panels[1].width")
        expectEqual(
            ManifestRefusal.badHosts.text,
            "bifrost-module.json can only list hosts on open-links, with 1 to 10 domain "
                + "names such as example.com or *.example.com.")
        expectEqual(
            ManifestRefusal.reservedName("Event log").text,
            "bifrost-module.json can't use the name of one of Bifrost's own panels: "
                + "Event log")
        expectEqual(
            ManifestRefusal.badRequires.text,
            #"Invalid requires in bifrost-module.json. Expected a non-empty object, "#
                + #"e.g. {"slack": 1}."#)
        expectEqual(
            ManifestRefusal.tooManyRequires.text, "requires supports up to 32 capabilities.")
        expectEqual(
            ManifestRefusal.badRequiresName("requires.Slack").text,
            "requires.Slack: Invalid capability name. Use 2\u{2013}40 lowercase letters, "
                + "digits or hyphens, starting with a letter.")
        expectEqual(
            ManifestRefusal.badRequiresRevision("requires.slack").text,
            "requires.slack must be an integer from 1 to 9999.")
    }

    // The cases manifest.test.ts reads too, so the two validators are held to one table: requires
    // left out or given, with the refusal and the path it names, or none for one Bifrost takes,
    // whose entries come back as whole numbers. The table's texts are the ones both give, word for
    // word, each in pieces so no line of the file gets too long, with the path in place of {path}.
    @Test func requiresTakesWhatTheSharedCasesSay() throws {
        let table = try ManifestCases.table()
        guard case .array(let cases)? = table["cases"], case .object(let texts)? = table["texts"]
        else {
            Issue.record("manifest-requires-cases.json has no cases or no texts")
            return
        }
        expectEqual(texts.count, 4)
        #expect(cases.count >= 20)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for item in cases {
            guard case .object(let fields) = item, case .string(let name)? = fields["name"] else {
                Issue.record("A case with no name: \(item)")
                continue
            }
            var changes: [String: String?] = [:]
            if let requires = fields["requires"] {
                let json = try encoder.encode(requires)
                changes["requires"] = String(decoding: json, as: UTF8.self)
            }
            let result = parse(manifest(changes))
            let shown: String
            if case .string(let text)? = fields["shown"] { shown = text } else { shown = "" }
            if case .failure(let refusal) = result, case .string(let code)? = fields["refusal"] {
                var text = ""
                if case .array(let pieces)? = texts[code] {
                    for case .string(let piece) in pieces { text += piece }
                }
                expectEqual(refusal.text, text.replacing("{path}", with: shown), "\(name)")
            }
            switch fields["refusal"] {
            case .string("badRequires")?:
                expectEqual(result, .failure(.badRequires), "\(name)")
            case .string("tooManyRequires")?:
                expectEqual(result, .failure(.tooManyRequires), "\(name)")
            case .string("badRequiresName")?:
                expectEqual(result, .failure(.badRequiresName(shown)), "\(name)")
            case .string("badRequiresRevision")?:
                expectEqual(result, .failure(.badRequiresRevision(shown)), "\(name)")
            case .null?:
                let taken = try? result.get()
                let expected = wholeNumbers(fields["requires"])
                #expect(taken != nil && taken?.requires == expected, "\(name)")
            default:
                Issue.record("\(name) has a refusal this test doesn't know")
            }
        }
    }

    // A manifest with requires keeps it through the stores' round trip, so a module that needs a
    // later capability still needs it after a restart, and the encode leaves it out when there's
    // none.
    @Test func requiresComesBackFromTheStores() throws {
        let parsed = try parse(manifest(["requires": #"{"slack":3,"discuss":2}"#])).get()
        expectEqual(parsed.requires, ["slack": 3, "discuss": 2])
        #expect(ModuleStoreFiles.passesLoad(parsed))
        let stored = try JSONEncoder().encode(parsed)
        expectEqual(ModuleManifest.parse(stored, stored: true), .success(parsed))
        let plain = try parse(manifest()).get()
        #expect(plain.requires == nil)
        let text = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!text.contains("requires"))
    }

    // requires comes after suggests and before the version, so a manifest refused for anything
    // checked before it gets the answer it got before requires came in, even with requires wrong
    // too, and one with requires wrong as well as a later key hears about requires.
    @Test func requiresIsCheckedAfterSuggests() {
        let rows: [(String, String, ManifestRefusal)] = [
            ("bad id", manifest(["id": quoted("A"), "requires": "{}"]), .badID),
            ("bad name", manifest(["name": quoted(""), "requires": "[]"]), .badName),
            ("bad panels", manifest(["panels": "[]", "requires": #"{"Slack":1}"#]), .badPanels),
            (
                "unknown permission",
                manifest(["permissions": asks(["read-files"]), "requires": "{}"]),
                .unknownPermission("read-files")
            ),
            ("bad suggests", manifest(["suggests": "1", "requires": "{}"]), .badSuggests),
            (
                "bad version", manifest(["version": "1", "requires": #"{"slack":0}"#]),
                .badRequiresRevision("requires.slack")
            ),
            ("bad hash", manifest(["codeSha256": quoted("x"), "requires": "{}"]), .badRequires),
        ]
        for (label, json, refusal) in rows {
            expectEqual(parse(json), .failure(refusal), "\(label)")
        }
        // A key inside requires names a capability, so it's never an unknown key.
        let later = try? parse(manifest(["requires": #"{"some-later-capability":2}"#])).get()
        expectEqual(later?.requires, ["some-later-capability": 2])
    }

    // open-links can name 1 to 10 hosts, each once and each one LinkHost takes as written, and no
    // other permission can name any. What it names comes back from the stores' round trip as it
    // was, so a dev or installed module keeps its hosts across a restart.
    @Test func hostsOnlyGoOnOpenLinks() throws {
        func links(_ hosts: String, id: String = "open-links") -> String {
            #"[{"id":"\#(id)","reason":"To open pages.","hosts":\#(hosts)}]"#
        }
        let eleven = "[" + (0..<11).map { #""h\#($0).example""# }.joined(separator: ",") + "]"
        let ten = "[" + (0..<10).map { #""h\#($0).example""# }.joined(separator: ",") + "]"
        let rows: [(String, String)] = [
            ("on notify", links(#"["example.com"]"#, id: "notify")),
            ("on slack-read", links(#"["example.com"]"#, id: "slack-read")),
            ("an empty list", links("[]")),
            ("eleven", links(eleven)),
            ("not a list", links(#""example.com""#)),
            ("null", links("null")),
            ("a number", links("[1]")),
            ("a repeat", links(#"["example.com","example.com"]"#)),
            ("upper case", links(#"["Example.com"]"#)),
            ("an IP address", links(#"["127.0.0.1"]"#)),
            ("a local name", links(#"["printer.local"]"#)),
            ("a wide wildcard", links(#"["*.com"]"#)),
            ("a URL", links(#"["https://example.com"]"#)),
            ("U+202E", links(#"["exa\u202Emple.com"]"#)),
        ]
        for (label, list) in rows {
            expectEqual(parse(manifest(["permissions": list])), .failure(.badHosts), "\(label)")
        }
        let named = try parse(manifest(["permissions": links(#"["example.com","*.example.org"]"#)]))
            .get()
        expectEqual(named.permissions.first?.hosts, ["example.com", "*.example.org"])
        expectEqual(named.linkHosts, ["example.com", "*.example.org"])
        expectEqual(named.tier, .permissive)
        let most = try parse(manifest(["permissions": links(ten)])).get()
        expectEqual(most.linkHosts?.count, 10)
        for kept in [named, most] {
            expectEqual(ModuleManifest.parse(try JSONEncoder().encode(kept)), .success(kept))
        }
    }

    // An open-links with no hosts parses with none, and every one of its links asks. slack-read
    // names no target in the manifest, as the user picks its channels.
    @Test func anOpenLinksWithNoHostsAsksForEveryLink() throws {
        let list = #"[{"id":"open-links","reason":"To open pages."},"#
            + #"{"id":"slack-read","reason":"To show messages."}]"#
        let parsed = try parse(manifest(["permissions": list])).get()
        expectEqual(parsed.permissions.map(\.hosts), [[], []])
        expectEqual(parsed.linkHosts, [])
        expectEqual(PermissionNotes.links(parsed.linkHosts ?? []), "Every link asks you first.")
        expectEqual(ModuleManifest.parse(try JSONEncoder().encode(parsed)), .success(parsed))
        let text = String(decoding: try JSONEncoder().encode(parsed), as: UTF8.self)
        #expect(!text.contains("hosts"))
    }

    // A key Bifrost doesn't know, at any level, is named by its path. Bifrost writes the path
    // itself, and the author's key keeps only ASCII letters, digits, "-", "." and "_", the rest
    // as "?", with the whole path cut at 60 scalars. Of two unknown keys at one level the first in
    // sorted order is named, whatever order the file has them in, and the top level is checked
    // before the levels inside it. An empty key is named as "".
    @Test func eachUnknownKeyIsRefusedByItsPath() {
        let twoPanels = #"[{"id":"main","title":"A"},{"id":"side","title":"B","width":300}]"#
        let hidden = #"ab\u202E"# + String(repeating: "c", count: 97)
        let nested = #"x\u202E"# + String(repeating: "y", count: 80)
        let rows: [(String, String, String)] = [
            ("two at the top", String(manifest().dropLast()) + #","zeta":1,"alpha":1}"#, "alpha"),
            (
                "two in a panel",
                manifest(["panels": #"[{"id":"main","title":"A","zeta":1,"alpha":1}]"#]),
                "panels[0].alpha"
            ),
            ("the top before a panel", manifest(["panels": twoPanels, "zeta": "1"]), "zeta"),
            ("an empty key", manifest(["": "1"]), "\"\""),
            (
                "an empty key in a panel",
                manifest(["panels": #"[{"id":"main","title":"A","":1}]"#]), "panels[0].\"\""
            ),
            ("at the top", manifest(["colour": quoted("red")]), "colour"),
            ("upper case", manifest(["Colour": quoted("red")]), "Colour"),
            ("in a panel", manifest(["panels": twoPanels]), "panels[1].width"),
            (
                "in a permission",
                manifest(["permissions": #"[{"id":"notify","reason":"To help.","scope":"all"}]"#]),
                "permissions[0].scope"
            ),
            ("in suggests", manifest(["suggests": #"{"model":"haiku","tools":["x"]}"#]),
             "suggests.tools"),
            (
                "with U+202E", manifest([hidden: "1"]),
                "ab?" + String(repeating: "c", count: 57)
            ),
            (
                "with U+202E in a panel",
                manifest(["panels": #"[{"id":"main","title":"A","\#(nested)":1}]"#]),
                "panels[0].x?" + String(repeating: "y", count: 48)
            ),
            ("the old later key", manifest(["later": #"{"slack":["read"]}"#]), "later"),
        ]
        for (label, json, path) in rows {
            expectEqual(parse(json), .failure(.unknownKey(path)), "\(label)")
            if case .failure(.unknownKey(let shown)) = parse(json) {
                #expect(shown.unicodeScalars.count <= 60, "\(label)")
            }
        }
    }

    // A module for a newer Bifrost may well have keys this one doesn't know, so it hears that it
    // needs a newer version rather than which key.
    @Test func aNewerFrameworkWinsOverUnknownKeys() {
        expectEqual(
            parse(manifest(["framework": "2", "colour": quoted("red")])),
            .failure(.newerFramework))
        expectEqual(
            parse(manifest(["framework": nil, "colour": quoted("red")])),
            .failure(.olderFramework))
    }

    // R3: the framework, then every level's keys, then the checks 1A and 1B had, then the
    // version, then the code hash, so the refusals those tables pinned keep their answers.
    @Test func theChecksGoInOrder() {
        let rows: [(String, String, ManifestRefusal)] = [
            ("unknown key and bad id", manifest(["id": quoted("A"), "colour": "1"]),
             .unknownKey("colour")),
            (
                "unknown panel key and bad id",
                manifest(["id": quoted("A"), "panels": #"[{"id":"main","title":"A","w":1}]"#]),
                .unknownKey("panels[0].w")
            ),
            ("bad suggests and no version", manifest(["suggests": "1", "version": nil]),
             .badSuggests),
            ("bad id and no version", manifest(["id": quoted("A"), "version": nil]), .badID),
            (
                "bad version and bad hash",
                manifest(["version": quoted("1"), "codeSha256": quoted("x")]), .badVersion
            ),
            (
                "bad icon and bad version",
                manifest([
                    "panels": #"[{"id":"main","title":"A","icon":"rocket"}]"#, "version": "1",
                ]),
                .badIcon
            ),
        ]
        for (label, json, refusal) in rows {
            expectEqual(parse(json), .failure(refusal), "\(label)")
        }
    }

    // MAJOR.MINOR.PATCH with no leading zeros, then an optional pre-release of identifiers that
    // aren't empty and, when they're all digits, have no leading zero either. No build part and
    // 40 characters at most.
    @Test func eachBadVersionIsRefused() {
        let long = "1.0.0-" + String(repeating: "a", count: 35)
        let rows: [(String, String?)] = [
            ("missing", nil), ("a number", "1"), ("null", "null"), ("1.2", quoted("1.2")),
            ("01.2.3", quoted("01.2.3")), ("1.2.3+build", quoted("1.2.3+build")),
            ("1.2.3-", quoted("1.2.3-")), ("41 characters", quoted(long)),
            ("v1.2.3", quoted("v1.2.3")), ("1.2.3-be ta", quoted("1.2.3-be ta")),
            ("1.0.0-01", quoted("1.0.0-01")), ("1.0.0-a..b", quoted("1.0.0-a..b")),
        ]
        for (label, version) in rows {
            expectEqual(parse(manifest(["version": version])), .failure(.badVersion), "\(label)")
        }
        let forty = String(long.dropLast())
        expectEqual((try? parse(manifest(["version": quoted(forty)])).get())?.version.text, forty)
    }

    @Test func aPanelIconIsAModuleIcon() {
        func icon(_ value: String) -> Result<ModuleManifest, ManifestRefusal> {
            parse(manifest(["panels": #"[{"id":"main","title":"A","icon":\#(value)}]"#]))
        }
        expectEqual((try? icon(quoted("list")).get())?.panels.first?.icon, "list")
        expectEqual(icon(quoted("rocket")), .failure(.badIcon))
        expectEqual(icon(quoted("List")), .failure(.badIcon))
        expectEqual(icon("1"), .failure(.badIcon))
        expectEqual(icon("null"), .failure(.badIcon))
        #expect((try? parse(manifest()).get())?.panels.first?.icon == nil)
        for name in ModuleIcons.names {
            expectEqual((try? icon(quoted(name)).get())?.panels.first?.icon, name, "\(name)")
        }
    }

    // The SHA-256 of module.js in the form Bifrost writes it, so a plain comparison is enough.
    @Test func codeSha256IsSixtyFourLowerHex() {
        expectEqual((try? parse(manifest(["codeSha256": quoted(hash)])).get())?.codeSha256, hash)
        let rows: [(String, String)] = [
            ("upper case", quoted(hash.uppercased())),
            ("63 characters", quoted(String(hash.dropLast()))),
            ("65 characters", quoted(hash + "0")),
            ("a g", quoted("g" + String(hash.dropFirst()))),
            ("a number", "1"), ("null", "null"),
        ]
        for (label, value) in rows {
            expectEqual(
                parse(manifest(["codeSha256": value])), .failure(.badCodeHash), "\(label)")
        }
    }
}
