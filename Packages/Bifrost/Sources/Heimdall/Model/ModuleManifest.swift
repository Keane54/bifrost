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

// What bifrost-module.json says about a module. 1A reads only these keys, so any other key, the
// version included, is ignored.
package struct ModuleManifest: Codable, Sendable, Equatable {
    package let id: String
    package let name: String
    package let framework: Int
    package let panels: [ModulePanel]

    // The framework versions this Bifrost can run.
    package static let frameworks: ClosedRange<Int> = 1...1

    private static let idLength = 2...40
    private static let nameLength = 1...40
    private static let panelCount = 1...8
    private static let panelIDLength = 1...30

    package init(id: String, name: String, framework: Int, panels: [ModulePanel]) {
        self.id = id
        self.name = name
        self.framework = framework
        self.panels = panels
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
            let panels = try Self.panels(fields["panels"])
            return .success(ModuleManifest(id: id, name: name, framework: version, panels: panels))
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
        guard case .string(let id)? = value, idLength.contains(id.utf8.count),
            let first = id.utf8.first, isLowerLetter(first), id.utf8.allSatisfy(isIDByte)
        else { throw .badID }
        return id
    }

    // A name or a panel title, which share a length, fits on one line with no hidden characters.
    private static func label(_ value: WireValue?, refusal: ManifestRefusal)
        throws(ManifestRefusal) -> String
    {
        guard case .string(let text)? = value, nameLength.contains(text.utf16.count),
            !hasUnsafeCharacter(text)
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

    // The texts the user approved with the mockup on 2026-11-30.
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
        }
    }
}
