import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// One panel a module draws, as its manifest names it. The module puts a Panel node with this id
// under its root, and Bifrost shows it with this title.
package struct ModulePanel: Codable, Sendable, Equatable {
    package let id: String
    package let title: String

    package init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

// What bifrost-module.json says about a module. Bifrost reads only these keys, so any other key,
// the version included, is ignored.
package struct ModuleManifest: Codable, Sendable, Equatable {
    package let id: String
    package let name: String
    package let framework: Int
    package let panels: [ModulePanel]
    // What the module asks for, in the manifest's order, and what it suggests for its jobs.
    package let permissions: [PermissionRequest]
    package let suggests: JobSuggestion?

    // The framework versions this Bifrost can run.
    package static let frameworks: ClosedRange<Int> = 1...1

    private static let idLength = 2...40
    private static let nameLength = 1...40
    private static let panelCount = 1...8
    private static let panelIDLength = 1...30
    private static let reasonLength = 1...200
    private static let dailyCaps = CallLimits.standard.dailyCapRange
    // The names Bifrost's own parts go by, which no module can take as its id or name, so a
    // notification or a heading can't pass for one of Bifrost's.
    private static let reserved: Set<String> = ["bifrost", "heimdall"]
    // The quote marks a reason can't hold, as the approval and Settings show it in quotes, and
    // one of these would close them and let the rest read as Bifrost's own words.
    private static let quotes: Set<Unicode.Scalar> = [
        "\u{22}", "\u{AB}", "\u{BB}", "\u{201C}", "\u{201D}",
    ]
    // Letters that draw as an empty space: the blank braille pattern and the Hangul fillers.
    private static let blankLetters: Set<Unicode.Scalar> = [
        "\u{115F}", "\u{1160}", "\u{2800}", "\u{3164}", "\u{FFA0}",
    ]

    private enum CodingKeys: String, CodingKey {
        case id, name, framework, panels, permissions, suggests
    }

    package init(
        id: String, name: String, framework: Int, panels: [ModulePanel],
        permissions: [PermissionRequest] = [], suggests: JobSuggestion? = nil
    ) {
        self.id = id
        self.name = name
        self.framework = framework
        self.panels = panels
        self.permissions = permissions
        self.suggests = suggests
    }

    // A dev modules entry saved before permissions came in has no permissions key, so a missing
    // one reads as none rather than dropping the module.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        framework = try container.decode(Int.self, forKey: .framework)
        panels = try container.decode([ModulePanel].self, forKey: .panels)
        permissions =
            try container.decodeIfPresent([PermissionRequest].self, forKey: .permissions) ?? []
        suggests = try container.decodeIfPresent(JobSuggestion.self, forKey: .suggests)
    }

    // The highest tier the module asks for, and Standard when it asks for nothing.
    package var tier: ModuleTier {
        permissions.map(\.permission.tier).max() ?? .standard
    }

    // Reads a manifest, or says what's wrong with it. The framework goes first, so a module built
    // for another version hears that rather than something about a key whose shape has moved on.
    // The nesting is checked before the decode, as the decoder recurses once for each level.
    package static func parse(_ data: Data) -> Result<ModuleManifest, ManifestRefusal> {
        guard JSONNesting.isWithin(data, depth: HostLimits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value
        else { return .failure(.notJSON) }
        do throws(ManifestRefusal) {
            let version = try Self.framework(fields["framework"])
            let id = try Self.moduleID(fields["id"])
            let name = try Self.label(fields["name"], refusal: .badName)
            if isReserved(name) { throw ManifestRefusal.badName }
            let panels = try Self.panels(fields["panels"])
            let permissions = try Self.permissions(fields["permissions"])
            let suggests = try Self.suggests(fields["suggests"])
            return .success(
                ModuleManifest(
                    id: id, name: name, framework: version, panels: panels,
                    permissions: permissions, suggests: suggests))
        } catch {
            return .failure(error)
        }
    }

    // A missing framework, or one that isn't a whole number, comes from before frameworks were
    // numbered, so it counts as older.
    private static func framework(_ value: WireValue?) throws(ManifestRefusal) -> Int {
        guard case .number(let number)? = value, number == number.rounded(.towardZero) else {
            throw .olderFramework
        }
        if number > Double(frameworks.upperBound) { throw .newerFramework }
        if number < Double(frameworks.lowerBound) { throw .olderFramework }
        return Int(number)
    }

    private static func moduleID(_ value: WireValue?) throws(ManifestRefusal) -> String {
        guard case .string(let id)? = value, isValidID(id), !isReserved(id) else { throw .badID }
        return id
    }

    // True for "Bifrost" or "Heimdall" in any case once everything that draws as nothing is
    // taken out, wherever it sits, so a space, a joiner or a blank braille pattern can't make a
    // name that reads as one of them pass.
    private static func isReserved(_ text: String) -> Bool {
        let shown = String(text.unicodeScalars.filter { !drawsNothing($0) })
        return reserved.contains(shown.lowercased())
    }

    // True for an id Load would take: 2 to 40 lower-case ASCII letters, digits and hyphens,
    // starting with a letter. The stores check an id with it too before it names a record or a
    // folder, so "..", "a/b" or a look-alike letter never reaches a path.
    package static func isValidID(_ id: String) -> Bool {
        guard idLength.contains(id.utf8.count), let first = id.utf8.first, isLowerLetter(first)
        else { return false }
        return id.utf8.allSatisfy(isIDByte)
    }

    // A name or a panel title, which share a length, fits on one line with no hidden characters,
    // isn't blank and has no character piled with combining marks.
    private static func label(_ value: WireValue?, refusal: ManifestRefusal)
        throws(ManifestRefusal) -> String
    {
        guard case .string(let text)? = value, nameLength.contains(text.utf16.count),
            !hasUnsafeCharacter(text), !isBlank(text), !hasStackedMarks(text)
        else { throw refusal }
        return text
    }

    private static func panels(_ value: WireValue?) throws(ManifestRefusal) -> [ModulePanel] {
        guard case .array(let items)? = value, panelCount.contains(items.count) else {
            throw .badPanels
        }
        var found: [ModulePanel] = []
        for item in items {
            guard case .object(let fields) = item, case .string(let id)? = fields["id"],
                panelIDLength.contains(id.utf8.count), id.utf8.allSatisfy(isIDByte),
                !found.contains(where: { $0.id == id })
            else { throw .badPanels }
            found.append(
                ModulePanel(id: id, title: try label(fields["title"], refusal: .badPanels)))
        }
        return found
    }

    // A missing list asks for nothing. The list holds each permission once at most, so a longer
    // one is refused before any entry is read. An unknown id is named, cleaned, so the author
    // hears which one this version can't give, and llm-jobs-auto can't come without llm-jobs.
    private static func permissions(_ value: WireValue?) throws(ManifestRefusal)
        -> [PermissionRequest]
    {
        guard let value else { return [] }
        guard case .array(let items) = value, items.count <= ModulePermission.allCases.count else {
            throw .badPermissions
        }
        var found: [PermissionRequest] = []
        for item in items {
            guard case .object(let fields) = item, case .string(let id)? = fields["id"] else {
                throw .badPermissions
            }
            guard let permission = ModulePermission(rawValue: id) else {
                throw .unknownPermission(printableID(id))
            }
            guard !found.contains(where: { $0.permission == permission }),
                case .string(let reason)? = fields["reason"],
                reasonLength.contains(reason.utf16.count), !hasUnsafeCharacter(reason),
                !isBlank(reason), !hasStackedMarks(reason),
                !reason.unicodeScalars.contains(where: quotes.contains)
            else { throw .badPermissions }
            found.append(PermissionRequest(permission: permission, reason: reason))
        }
        let asked = Set(found.map(\.permission))
        if asked.contains(.jobsAuto), !asked.contains(.jobs) { throw .badPermissions }
        return found
    }

    // Either key can be left out. The model has to be one --model takes, so the empty default
    // choice is refused, and the cap is a whole number Settings would take.
    private static func suggests(_ value: WireValue?) throws(ManifestRefusal) -> JobSuggestion? {
        guard let value else { return nil }
        guard case .object(let fields) = value else { throw .badSuggests }
        var model: ModelChoice?
        if let given = fields["model"] {
            guard case .string(let name) = given, let choice = ModelChoice(rawValue: name),
                choice != .standard
            else { throw .badSuggests }
            model = choice
        }
        var dailyCap: Int?
        if let given = fields["dailyCap"] {
            guard case .number(let number) = given, number == number.rounded(.towardZero),
                number >= Double(dailyCaps.lowerBound), number <= Double(dailyCaps.upperBound)
            else { throw .badSuggests }
            dailyCap = Int(number)
        }
        return JobSuggestion(model: model, dailyCap: dailyCap)
    }

    // A name, title or reason that would show as empty, as every character in it draws as
    // nothing.
    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(drawsNothing)
    }

    // True for a character that draws as nothing: white space and line breaks of any kind, a
    // format character (General Category Cf) such as a joiner or a bidi mark, anything Unicode
    // says a font can skip (variation selectors among them), and the letters that look blank.
    private static func drawsNothing(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        return properties.isWhitespace || properties.generalCategory == .format
            || properties.isDefaultIgnorableCodePoint || blankLetters.contains(scalar)
    }

    // An id that didn't pass the checks, made safe to show as it is: only a-z, 0-9, "-", "." and
    // "_" are kept, anything else becomes "?", so the id can't pass for a sentence of Bifrost's
    // own, and it stops at 40 scalars, as a single character can hold thousands of combining
    // marks. The refusal text and the dev modules store's log both use it.
    static func printableID(_ id: String) -> String {
        String(id.unicodeScalars.prefix(40).map { isShownInID($0) ? Character($0) : "?" })
    }

    private static func isShownInID(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        let byte = UInt8(scalar.value)
        return isIDByte(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_")
    }

    // IDs are lower-case ASCII letters, digits and hyphens, so a byte check is enough.
    private static func isIDByte(_ byte: UInt8) -> Bool {
        isLowerLetter(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            || byte == UInt8(ascii: "-")
    }

    private static func isLowerLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }
}

// Why Load turned a manifest down. Any JSON that isn't an object can't be a manifest, so it
// counts as not JSON.
package enum ManifestRefusal: Error, Equatable, Sendable {
    case notJSON, badID, badName, badPanels, newerFramework, olderFramework
    case badPermissions, badSuggests
    // A permission id this version doesn't know, already cleaned (printableID) for the text.
    case unknownPermission(String)

    // The texts the user approved with the mockups on 2026-11-30 and 2026-12-01. The approved
    // texts set the file and permission names in code style, which a plain error line can't
    // show, so they're written here without the backticks.
    package var text: String {
        switch self {
        case .notJSON:
            "bifrost-module.json isn't valid JSON."
        case .badID:
            "bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, "
                + "starting with a letter."
        case .badName:
            "bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters."
        case .badPanels:
            "bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 "
                + "lower-case letters, digits and hyphens, and a title of 1 to 40 characters."
        case .newerFramework:
            "This module needs a newer version of Bifrost."
        case .olderFramework:
            "This module was built for an older version of Bifrost."
        case .badPermissions:
            "bifrost-module.json needs each permission declared, with a known id, and a reason "
                + "of 1-200 characters. llm-jobs-auto needs llm-jobs too."
        case .unknownPermission(let id):
            "This module asks for a permission this version of Bifrost doesn't support: \(id)"
        case .badSuggests:
            "bifrost-module.json suggests only supports opus, sonnet or haiku models, with a "
                + "daily cap from 1-500."
        }
    }
}
