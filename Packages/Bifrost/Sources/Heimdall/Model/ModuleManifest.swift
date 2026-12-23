import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// One panel a module draws, as its manifest names it. The module puts a Panel node with this id
// under its root, and Bifrost shows it with this title. The icon is one of ModuleIcons.names, and
// a panel with none shows the puzzle. The encode leaves out a nil icon, so the parse takes the
// panel back as it was.
package struct ModulePanel: Codable, Sendable, Equatable {
    package let id: String
    package let title: String
    package let icon: String?

    package init(id: String, title: String, icon: String? = nil) {
        self.id = id
        self.title = title
        self.icon = icon
    }
}

// A well-formed manifest that holds something only a later SDK would write, such as a key, an icon
// or a model this Bifrost doesn't know, as far as a caller needs it to say why it can't run.
package struct LaterManifest: Sendable, Equatable {
    package let id: String
    package let version: ModuleVersion
    package let codeSha256: String?
    package let requires: [String: Int]?
    // The permissions it can't do without that this Bifrost doesn't know, in the manifest's order.
    package let requiredUnknown: [String]
    // What the manifest is refused for when this build meets everything it requires, which is the
    // first thing in it Bifrost doesn't know, most likely a typo.
    package let first: ManifestRefusal
}

// What a well-formed manifest reads as.
package enum ManifestReading: Sendable, Equatable {
    case manifest(ModuleManifest)
    case later(LaterManifest)

    package var codeSha256: String? {
        switch self {
        case .manifest(let manifest): manifest.codeSha256
        case .later(let later): later.codeSha256
        }
    }
}

// What bifrost-module.json says about a module. These are the only keys a manifest can hold, at
// each level, and the parse refuses any other, so a misspelt key is named rather than quietly
// doing nothing.
package struct ModuleManifest: Codable, Sendable, Equatable {
    package let id: String
    package let name: String
    package let framework: Int
    package let panels: [ModulePanel]
    // What the module asks for that this Bifrost knows, in the manifest's order, what it asks for
    // that only a later one does, and what it suggests for its jobs.
    package let permissions: [PermissionRequest]
    package let unknownPermissions: [UnknownPermission]
    package let suggests: JobSuggestion?
    // The lowest revision of each capability the module can't do without, or nil when it runs on
    // every host of its framework. HostInventory.unmet says which of them this build can't meet.
    package let requires: [String: Int]?
    package let version: ModuleVersion
    // The SHA-256 of module.js in lower-case hex, when the manifest gives one. An install needs
    // it, and when it's there module.js has to match it.
    package let codeSha256: String?

    // The framework versions this Bifrost can run.
    package static let frameworks: ClosedRange<Int> = 1...1

    private static let idLength = CallLimits.standard.manifestID
    private static let nameLength = CallLimits.standard.manifestName
    private static let panelCount = CallLimits.standard.manifestPanels
    private static let panelIDLength = CallLimits.standard.manifestPanelID
    private static let reasonLength = CallLimits.standard.manifestReason
    private static let permissionsMost = CallLimits.standard.manifestPermissions
    private static let dailyCaps = CallLimits.standard.dailyCapRange
    private static let hashLength = 64
    // The revisions a requires entry can name, and the most entries it can have.
    private static let requiresRevisions = 1...9999
    private static let requiresMost = CallLimits.standard.manifestRequires
    // The longest an unknown key's path gets in the refusal, in scalars.
    private static let pathLength = 60
    // The keys each level can hold.
    private static let topKeys: Set<String> = [
        "id", "name", "version", "framework", "codeSha256", "panels", "permissions", "suggests",
        "requires",
    ]
    private static let panelKeys: Set<String> = ["id", "title", "icon"]
    private static let permissionKeys: Set<String> = ["id", "reason", "hosts", "optional"]
    private static let suggestsKeys: Set<String> = ["model", "dailyCap"]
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
    // The hyphen the side bar puts between a button's name and what its dot says, as in "Daily
    // update - Not sent yet", and the dashes and minus signs that look like it.
    private static let dashes: Set<Unicode.Scalar> = [
        "\u{2D}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}",
        "\u{2212}", "\u{FE58}", "\u{FE63}", "\u{FF0D}",
    ]

    // The encode writes these, leaving out a nil suggests, requires and code hash, so what it
    // writes is a manifest the parse takes back as it was.
    private enum CodingKeys: String, CodingKey {
        case id, name, framework, panels, permissions, suggests, requires, version, codeSha256
    }

    package init(
        id: String, name: String, framework: Int, panels: [ModulePanel],
        permissions: [PermissionRequest] = [], unknownPermissions: [UnknownPermission] = [],
        suggests: JobSuggestion? = nil, requires: [String: Int]? = nil,
        version: ModuleVersion = .zero, codeSha256: String? = nil
    ) {
        self.id = id
        self.name = name
        self.framework = framework
        self.panels = panels
        self.permissions = permissions
        self.unknownPermissions = unknownPermissions
        self.suggests = suggests
        self.requires = requires
        self.version = version
        self.codeSha256 = codeSha256
    }

    // A dev modules entry saved before permissions came in has no permissions key, so a missing
    // one reads as none rather than dropping the module, and one saved before versions reads as
    // 0.0.0 until the next Reload reads the real one.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        framework = try container.decode(Int.self, forKey: .framework)
        panels = try container.decode([ModulePanel].self, forKey: .panels)
        let asked =
            try container.decodeIfPresent([StoredPermission].self, forKey: .permissions) ?? []
        permissions = asked.compactMap(\.known)
        unknownPermissions = asked.compactMap(\.unknown)
        suggests = try container.decodeIfPresent(JobSuggestion.self, forKey: .suggests)
        requires = try container.decodeIfPresent([String: Int].self, forKey: .requires)
        version = try container.decodeIfPresent(ModuleVersion.self, forKey: .version) ?? .zero
        codeSha256 = try container.decodeIfPresent(String.self, forKey: .codeSha256)
    }

    // The permissions this Bifrost doesn't know go after the ones it does, each as it came.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(framework, forKey: .framework)
        try container.encode(panels, forKey: .panels)
        var asked = container.nestedUnkeyedContainer(forKey: .permissions)
        for request in permissions { try asked.encode(request) }
        for request in unknownPermissions { try asked.encode(request) }
        try container.encodeIfPresent(suggests, forKey: .suggests)
        try container.encodeIfPresent(requires, forKey: .requires)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(codeSha256, forKey: .codeSha256)
    }

    // The highest tier the module asks for, and Standard when it asks for nothing.
    package var tier: ModuleTier {
        permissions.map(\.permission.tier).max() ?? .standard
    }

    // The permissions the module can't do without that this Bifrost doesn't know, which make it
    // incompatible (HostInventory.incompatibility).
    package var requiredUnknown: [String] {
        unknownPermissions.filter { !$0.optional }.map(\.id)
    }

    // The Event log's lines for the optional permissions the module asks for that this Bifrost
    // doesn't have, leaving out any the version it replaces asked for too, so a module that's
    // reloaded over and over says it once.
    package func unavailableLines(after old: ModuleManifest? = nil) -> [String] {
        let said = Set(old?.unknownPermissions.map(\.id) ?? [])
        return unknownPermissions.filter { $0.optional && !said.contains($0.id) }.map {
            "\(id): \($0.id) is optional and isn't available in this version."
        }
    }

    // The manifest, for a caller with no inventory to ask, or what's wrong with it. A manifest
    // with something only a later SDK would write, or a permission it can't do without that this
    // Bifrost doesn't know, is refused for the first such thing in it.
    package static func parse(
        _ data: Data, stored: Bool = false
    ) -> Result<ModuleManifest, ManifestRefusal> {
        read(data, stored: stored).flatMap { reading in
            switch reading {
            case .later(let later): .failure(later.first)
            case .manifest(let manifest):
                if let id = manifest.requiredUnknown.first {
                    .failure(.unknownPermission(id))
                } else {
                    .success(manifest)
                }
            }
        }
    }

    // Reads a manifest, or says what's wrong with it. The framework goes first, so a module built
    // for another version hears that rather than something about a key whose shape has moved on,
    // and every level's keys come next. Then each value is checked in the order 1A and 1B
    // checked them, then requires, with the version and the code hash last, so a manifest those
    // checks refused still gets the same answer. The nesting is checked before the decode, as the
    // decoder recurses once for each level.
    //
    // A key, an icon or a model this Bifrost doesn't know doesn't end the read, as only a later
    // SDK may know it, and nor does a permission, or more panels, permissions, hosts, requires
    // entries or daily jobs than this Bifrost has room for. The rest is still held to every rule,
    // each entry of a list that's too long included, which the manifest's cap in bytes
    // (ModuleFolder.manifestBytes) bounds, so what's done for each entry can't grow with the list.
    // A manifest that's malformed is refused as that whatever else it holds, naming the first thing
    // found in it, and one that isn't comes back as .later or with its unknown permissions. The
    // caller then finishes its own checks, such as the hashes, before it asks the inventory whether
    // the module is incompatible or the manifest just has a typo.
    //
    // A stored manifest is one Bifrost already keeps, in a store's entry or the installed copy a
    // start reads again. It gets every check but the side bar names, so a module that took one
    // before that rule came in keeps running until its next update or Reload brings a new
    // manifest, which refuses it (user decision, 2026-12-09).
    package static func read(
        _ data: Data, stored: Bool = false
    ) -> Result<ManifestReading, ManifestRefusal> {
        guard JSONNesting.isWithin(data, depth: HostLimits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value
        else { return .failure(.notJSON) }
        var strange = Strange()
        do throws(ManifestRefusal) {
            let framework = try Self.framework(fields["framework"])
            if let key = Self.unknownKey(in: fields) { strange.note(key) }
            let id = try Self.moduleID(fields["id"])
            let name = try Self.label(fields["name"], refusal: .badName)
            if isReserved(name) { throw ManifestRefusal.badName }
            if !stored, let builtIn = builtInName(name) {
                throw ManifestRefusal.reservedName(builtIn)
            }
            let panels = try Self.panels(fields["panels"], strange: &strange)
            let (permissions, unknown) = try Self.permissions(
                fields["permissions"], strange: &strange)
            let suggests = try Self.suggests(fields["suggests"], strange: &strange)
            let requires = try Self.requires(fields["requires"], strange: &strange)
            let version = try Self.version(fields["version"])
            let codeSha256 = try Self.codeHash(fields["codeSha256"])
            if strange.isLater, let first = strange.first {
                return .success(
                    .later(
                        LaterManifest(
                            id: id, version: version, codeSha256: codeSha256, requires: requires,
                            requiredUnknown: unknown.filter { !$0.optional }.map(\.id),
                            first: first)))
            }
            return .success(
                .manifest(
                    ModuleManifest(
                        id: id, name: name, framework: framework, panels: panels,
                        permissions: permissions, unknownPermissions: unknown,
                        suggests: suggests, requires: requires, version: version,
                        codeSha256: codeSha256)))
        } catch {
            return .failure(strange.first ?? error)
        }
    }

    // What a read has met that only a later SDK may know. later is false for a permission, which
    // the manifest can carry on its own without losing anything else it says.
    private struct Strange {
        var first: ManifestRefusal?
        var isLater = false

        mutating func note(_ refusal: ManifestRefusal, later: Bool = true) {
            if first == nil { first = refusal }
            if later { isLater = true }
        }
    }

    // The top level, each panel, each permission and suggests hold only their own keys, apart from
    // a permission this Bifrost doesn't know, whose keys are for the later one that does, as hosts
    // is for open-links. This is the first other key, or nil. A level whose value has the wrong
    // shape is left for its own check to refuse. When a level has more than one unknown key, the
    // first in sorted order is named, so the refusal doesn't change from one read to the next.
    private static func unknownKey(in fields: [String: WireValue]) -> ManifestRefusal? {
        if let key = unknownKey(in: fields, known: topKeys, path: "") { return key }
        if case .array(let items)? = fields["panels"] {
            for (index, item) in items.enumerated() {
                guard case .object(let panel) = item else { continue }
                let path = "panels[\(index)]."
                if let key = unknownKey(in: panel, known: panelKeys, path: path) { return key }
            }
        }
        if case .array(let items)? = fields["permissions"] {
            for (index, item) in items.enumerated() {
                guard case .object(let entry) = item, UnknownPermission(item) == nil else {
                    continue
                }
                let path = "permissions[\(index)]."
                if let key = unknownKey(in: entry, known: permissionKeys, path: path) {
                    return key
                }
            }
        }
        guard case .object(let suggests)? = fields["suggests"] else { return nil }
        return unknownKey(in: suggests, known: suggestsKeys, path: "suggests.")
    }

    // Bifrost writes the path to the level itself, so only the author's key is made printable,
    // and the whole path is cut at 60 scalars.
    private static func unknownKey(
        in fields: [String: WireValue], known: Set<String>, path: String
    ) -> ManifestRefusal? {
        guard let key = fields.keys.filter({ !known.contains($0) }).min() else { return nil }
        return .unknownKey(String((path + printableKey(key, limit: pathLength)).prefix(pathLength)))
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
        reserved.contains(shown(text))
    }

    // A name out of an entry Bifrost can't use, or nil when it isn't one a manifest could have, so
    // a row never shows a name that hides characters or reads as one of Bifrost's own.
    static func shownName(_ name: String) -> String? {
        guard let name = try? label(.string(name), refusal: .badName), !isReserved(name),
            builtInName(name) == nil
        else { return nil }
        return name
    }

    // The side bar name (BuiltInNames.sideBar) the text reads as, matched as isReserved matches,
    // so "event LOG" is Event log. A text that goes on from a side bar name with a space and then
    // a dash reads as that button's dot tooltip, such as "Daily update - Not sent yet", so it
    // counts as the name too, while "Settings-sync" has no space before its dash and is fine. It
    // comes back as Bifrost writes it, so the refusal never repeats the author's own text.
    private static func builtInName(_ text: String) -> String? {
        let name = shown(text)
        let scalars = Array(text.unicodeScalars)
        let tooltipDashes = scalars.indices.filter {
            dashes.contains(scalars[$0]) && hasSpace(before: $0, in: scalars)
        }
        return BuiltInNames.sideBar.first { builtIn in
            let start = shown(builtIn)
            return name == start || tooltipDashes.contains { index in
                shown(String(String.UnicodeScalarView(scalars[..<index]))) == start
            }
        }
    }

    // True when what draws as nothing just before index holds something that draws as a space,
    // a white space or a blank letter, so "Settings \u{200C}- sync" has one and
    // "Settings\u{200C}-sync" doesn't.
    private static func hasSpace(before index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        scalars[..<index].reversed().prefix(while: drawsNothing).contains {
            $0.properties.isWhitespace || blankLetters.contains($0)
        }
    }

    // The text as it reads, with everything that draws as nothing taken out and in lower case.
    private static func shown(_ text: String) -> String {
        String(text.unicodeScalars.filter { !drawsNothing($0) }).lowercased()
    }

    // True for an id Load would take: 2 to 40 lower-case ASCII letters, digits and hyphens,
    // starting with a letter. The stores check an id with it too before it names a record or a
    // folder, so "..", "a/b" or a look-alike letter never reaches a path. What it takes never
    // widens, as an older Bifrost drops an entry with any other id and deletes its folder. A new
    // kind of name goes in a field of its own.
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

    private static func panels(_ value: WireValue?, strange: inout Strange)
        throws(ManifestRefusal) -> [ModulePanel]
    {
        guard case .array(let items)? = value, items.count >= panelCount.lowerBound else {
            throw .badPanels
        }
        if items.count > panelCount.upperBound { strange.note(.badPanels) }
        var found: [ModulePanel] = []
        var ids: Set<String> = []
        for item in items {
            guard case .object(let fields) = item, case .string(let id)? = fields["id"],
                panelIDLength.contains(id.utf8.count), id.utf8.allSatisfy(isIDByte),
                ids.insert(id).inserted
            else { throw .badPanels }
            let title = try label(fields["title"], refusal: .badPanels)
            let icon = try icon(fields["icon"], strange: &strange)
            found.append(ModulePanel(id: id, title: title, icon: icon))
        }
        return found
    }

    // A name this Bifrost has no icon for may be a later one's, so it's only noted.
    private static func icon(_ value: WireValue?, strange: inout Strange)
        throws(ManifestRefusal) -> String?
    {
        guard let value else { return nil }
        guard case .string(let name) = value else { throw .badIcon }
        guard ModuleIcons.names.contains(name) else {
            strange.note(.badIcon)
            return nil
        }
        return name
    }

    // A missing list asks for nothing. The list holds each permission once at most and 32 in all,
    // where more is only noted, before any entry, and optional is only ever true. A well-formed
    // entry with an id this version doesn't know comes back beside the ones it does, and an id that
    // isn't well formed is refused by name, cleaned. llm-jobs-auto can't come without llm-jobs, and
    // a module that can't run without llm-jobs-auto can't run without llm-jobs either. Only
    // open-links can name hosts.
    private static func permissions(_ value: WireValue?, strange: inout Strange)
        throws(ManifestRefusal) -> ([PermissionRequest], [UnknownPermission])
    {
        guard let value else { return ([], []) }
        guard case .array(let items) = value else { throw .badPermissions }
        if items.count > permissionsMost { strange.note(.badPermissions) }
        var found: [PermissionRequest] = []
        var unknown: [UnknownPermission] = []
        var ids: Set<String> = []
        for item in items {
            guard case .object(let fields) = item, case .string(let id)? = fields["id"] else {
                throw .badPermissions
            }
            let permission = ModulePermission(rawValue: id)
            if permission == nil, !UnknownPermission.isWellFormed(id) {
                throw .unknownPermission(printableID(id))
            }
            guard ids.insert(id).inserted, isReason(fields["reason"]),
                case .string(let reason)? = fields["reason"],
                fields["optional"] == nil || fields["optional"] == .bool(true)
            else { throw .badPermissions }
            guard let permission else {
                guard let later = UnknownPermission(item) else { throw .badPermissions }
                unknown.append(later)
                if !later.optional { strange.note(.unknownPermission(id), later: false) }
                continue
            }
            let hosts = try Self.hosts(fields["hosts"], on: permission, strange: &strange)
            found.append(
                PermissionRequest(
                    permission: permission, reason: reason, hosts: hosts,
                    optional: fields["optional"] != nil))
        }
        if let auto = found.first(where: { $0.permission == .jobsAuto }) {
            guard let jobs = found.first(where: { $0.permission == .jobs }),
                auto.optional || !jobs.optional
            else { throw .badPermissions }
        }
        return (found, unknown)
    }

    // The author's reason, 1 to 200 characters on one line, with nothing in it that could hide or
    // pass for Bifrost's own words.
    private static func isReason(_ value: WireValue?) -> Bool {
        guard case .string(let reason)? = value else { return false }
        return reasonLength.contains(reason.utf16.count) && !hasUnsafeCharacter(reason)
            && !isBlank(reason) && !hasStackedMarks(reason)
            && !reason.unicodeScalars.contains(where: quotes.contains)
    }

    // Left out, open-links names no host and every link asks. Given, it's 1 to 10 patterns that
    // LinkHost takes as written, each once, so the approval shows exactly what the module named.
    // More than 10 is only noted.
    private static func hosts(
        _ value: WireValue?, on permission: ModulePermission, strange: inout Strange
    ) throws(ManifestRefusal) -> [String] {
        guard let value else { return [] }
        guard permission == .openLinks, case .array(let items) = value, !items.isEmpty else {
            throw .badHosts
        }
        if items.count > LinkHost.most { strange.note(.badHosts) }
        var found: [String] = []
        var seen: Set<String> = []
        for item in items {
            guard case .string(let text) = item, let host = LinkHost.parse(text),
                seen.insert(host).inserted
            else { throw .badHosts }
            found.append(host)
        }
        return found
    }

    // Either key can be left out. The model has to be one jobs.json lists, so an empty name, which
    // is ModelChoice's default, is refused, while another may be a later Bifrost's and is only
    // noted. The cap is a whole number Settings would take, and one over the most it takes is only
    // noted too, and never made an Int, as it can be past any Int there is.
    private static func suggests(_ value: WireValue?, strange: inout Strange)
        throws(ManifestRefusal) -> JobSuggestion?
    {
        guard let value else { return nil }
        guard case .object(let fields) = value else { throw .badSuggests }
        var model: JobModel?
        if let given = fields["model"] {
            guard case .string(let name) = given, name != ModelChoice.standard.rawValue else {
                throw .badSuggests
            }
            model = JobModel(rawValue: name)
            if model == nil { strange.note(.badSuggests) }
        }
        var dailyCap: Int?
        if let given = fields["dailyCap"] {
            guard case .number(let number) = given, number == number.rounded(.towardZero),
                number >= Double(dailyCaps.lowerBound)
            else { throw .badSuggests }
            if number > Double(dailyCaps.upperBound) {
                strange.note(.badSuggests)
            } else {
                dailyCap = Int(number)
            }
        }
        return JobSuggestion(model: model, dailyCap: dailyCap)
    }

    // Left out, the module runs on every host of its framework. Given, it's an object with 1 to 32
    // entries, each a capability named in the id shape with a whole number from 1 to 9999. A name
    // this build doesn't know isn't wrong, as a newer module can need a capability an older Bifrost
    // has never heard of, and the host's own check refuses that once the module is read. More than
    // 32 is only noted, before any entry, and then the first bad entry in sorted order is named, so
    // the refusal doesn't change from one read to the next.
    private static func requires(_ value: WireValue?, strange: inout Strange)
        throws(ManifestRefusal) -> [String: Int]?
    {
        guard let value else { return nil }
        guard case .object(let fields) = value, !fields.isEmpty else { throw .badRequires }
        if fields.count > requiresMost { strange.note(.tooManyRequires) }
        var found: [String: Int] = [:]
        for name in fields.keys.sorted() {
            guard isValidID(name) else { throw .badRequiresName(requiresPath(name)) }
            guard case .number(let number)? = fields[name], number == number.rounded(.towardZero),
                number >= Double(requiresRevisions.lowerBound),
                number <= Double(requiresRevisions.upperBound)
            else { throw .badRequiresRevision(requiresPath(name)) }
            found[name] = Int(number)
        }
        return found
    }

    // A requires entry's path as its refusal names it, with the author's key made printable and
    // the whole path cut at 60 scalars, as an unknown key's is.
    private static func requiresPath(_ name: String) -> String {
        String(("requires." + printableKey(name, limit: pathLength)).prefix(pathLength))
    }

    private static func version(_ value: WireValue?) throws(ManifestRefusal) -> ModuleVersion {
        guard case .string(let text)? = value, let version = ModuleVersion.parse(text) else {
            throw .badVersion
        }
        return version
    }

    // Left out, a module has no hash to check, which only a dev module may do. When it's there
    // it's in the form ModuleCode.sha256 writes, so a plain comparison is enough.
    private static func codeHash(_ value: WireValue?) throws(ManifestRefusal) -> String? {
        guard let value else { return nil }
        guard case .string(let hash) = value, hash.utf8.count == hashLength,
            hash.utf8.allSatisfy(isLowerHex)
        else { throw .badCodeHash }
        return hash
    }

    // A name, title or reason that would show as empty, as every character in it draws as
    // nothing. A Button's words go by it too.
    static func isBlank(_ text: String) -> Bool {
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

    // An author's key, or some other short text of theirs, made safe to show in a refusal: ASCII
    // letters of either case, digits, "-", "." and "_" stay and anything else becomes "?", so it
    // can't pass for a sentence of Bifrost's own, and it stops at limit scalars, as a single
    // character can hold thousands of combining marks.
    static func printable(_ text: String, limit: Int) -> String {
        String(text.unicodeScalars.prefix(limit).map { isShownInText($0) ? Character($0) : "?" })
    }

    // An author's JSON key as a refusal names it. An empty key would leave the refusal ending in
    // nothing, so Bifrost writes "" in its place, which printable can't give, as it never keeps a
    // quote mark.
    static func printableKey(_ key: String, limit: Int) -> String {
        key.isEmpty ? "\"\"" : printable(key, limit: limit)
    }

    private static func isShownInText(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        let byte = UInt8(scalar.value)
        return isShownInID(scalar) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    private static func isLowerHex(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
    }

    // IDs are lower-case ASCII letters, digits and hyphens, so a byte check is enough.
    static func isIDByte(_ byte: UInt8) -> Bool {
        isLowerLetter(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            || byte == UInt8(ascii: "-")
    }

    private static func isLowerLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }
}

// One entry of a stored manifest's permissions, which is one this Bifrost knows or one it doesn't.
private struct StoredPermission: Decodable {
    var known: PermissionRequest?
    var unknown: UnknownPermission?

    private enum Key: String, CodingKey {
        case id
    }

    init(from decoder: any Decoder) throws {
        let id = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .id)
        if ModulePermission(rawValue: id) == nil {
            unknown = try UnknownPermission(from: decoder)
        } else {
            known = try PermissionRequest(from: decoder)
        }
    }
}

// Why Load turned a manifest down. Any JSON that isn't an object can't be a manifest, so it
// counts as not JSON.
package enum ManifestRefusal: Error, Equatable, Sendable {
    case notJSON, badID, badName, badPanels, newerFramework, olderFramework
    case badPermissions, badSuggests, badVersion, badIcon, badCodeHash, badHosts
    // A name that reads as one of Bifrost's own side bar names, with that name as Bifrost
    // writes it (BuiltInNames.sideBar).
    case reservedName(String)
    // A permission id this version doesn't know, already cleaned (printableID) for the text.
    case unknownPermission(String)
    // The path of a key Bifrost doesn't know, such as panels[1].width, already made printable.
    case unknownKey(String)
    // requires isn't an object with at least one entry, or has more than 32.
    case badRequires, tooManyRequires
    // The path of a requires entry, such as requires.Slack, already made printable, whose name
    // isn't a capability name or whose revision isn't a whole number from 1 to 9999.
    case badRequiresName(String), badRequiresRevision(String)

    // The texts the user approved with the mockups on 2026-11-30, 2026-12-01 and 2026-12-07,
    // badHosts and reservedName with the plan on 2026-12-09, and the four requires texts with the
    // host inventory on 2026-12-17, the two for a bad entry starting with the entry's path. The
    // approved texts set the file, permission and key names in code style, which a plain error
    // line can't show, so they're written here without the backticks.
    package var text: String {
        switch self {
        case .notJSON:
            "bifrost-module.json isn't valid JSON."
        case .badID:
            "bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, "
                + "starting with a letter."
        case .badName:
            "bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters."
        case .reservedName(let name):
            "bifrost-module.json can't use the name of one of Bifrost's own panels: \(name)"
        case .badPanels:
            "bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 "
                + "lower-case letters, digits and hyphens, and a title of 1 to 40 characters."
        case .newerFramework:
            "This module needs a newer version of Bifrost."
        case .olderFramework:
            "This module was built for an older version of Bifrost."
        case .badPermissions:
            "bifrost-module.json needs up to 32 permissions, each declared once, with a known id, "
                + "a reason of 1-200 characters, and optional only ever true. llm-jobs-auto needs "
                + "llm-jobs too, and can't need it when llm-jobs is optional."
        case .unknownPermission(let id):
            "This module asks for a permission this version of Bifrost doesn't support: \(id)"
        case .badSuggests:
            "bifrost-module.json suggests only supports opus, sonnet or haiku models, with a "
                + "daily cap from 1-500."
        case .badVersion:
            "bifrost-module.json needs a version like 1.2.0."
        case .badIcon:
            "bifrost-module.json gives a panel an icon Bifrost doesn't have."
        case .badCodeHash:
            "bifrost-module.json needs codeSha256 to be 64 lower-case hex characters."
        case .badHosts:
            "bifrost-module.json can only list hosts on open-links, with 1 to 10 domain names "
                + "such as example.com or *.example.com."
        case .unknownKey(let path):
            "bifrost-module.json has a key Bifrost doesn't know: \(path)"
        case .badRequires:
            "Invalid requires in bifrost-module.json. Expected a non-empty object, e.g. "
                + "{\"slack\": 1}."
        case .tooManyRequires:
            "requires supports up to 32 capabilities."
        case .badRequiresName(let path):
            "\(path): Invalid capability name. Use 2\u{2013}40 lowercase letters, digits or "
                + "hyphens, starting with a letter."
        case .badRequiresRevision(let path):
            "\(path) must be an integer from 1 to 9999."
        }
    }
}
