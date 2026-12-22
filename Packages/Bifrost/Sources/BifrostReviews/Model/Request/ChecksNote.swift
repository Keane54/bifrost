// What the user should know about the checks of a round (docs/behaviour/reviews.md, "Checks that
// couldn't run"): which one couldn't run and which folder was closed to it, and a result that a
// closed folder makes doubtful. It never stops a fix, and nothing it says opens a folder.
import BifrostFoundation
import Foundation

// What the result file of a round says about its checks. The checks of the three kinds of result
// let the field through and this reads it on its own, so a list written the wrong way never costs
// a good fix: an entry it can't use is left out.
package struct ChecksClaim: Sendable, Equatable {
    package struct Missed: Sendable, Equatable {
        package var check: String
        package var path: String?

        package init(_ check: String, path: String? = nil) {
            self.check = check
            self.path = path
        }
    }

    // The field of the result with the checks that couldn't run.
    package static let field = "couldNotRun"
    package static let maxMissed = 10
    // The longest name of a check, in UTF-16 units.
    package static let maxCheck = 80

    package var state: ChecksState?
    package var missed: [Missed]

    package init(state: ChecksState?, missed: [Missed] = []) {
        self.state = state
        self.missed = missed
    }

    package init(_ data: Data) {
        let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object ?? [:]
        state = fields["checks"]?.string.flatMap(ChecksState.init(rawValue:))
        missed = (fields[Self.field]?.array ?? []).prefix(Self.maxMissed).compactMap { value in
            guard let check = value.object?["check"]?.string?.trimmed(), !check.isEmpty,
                check.utf16.count <= Self.maxCheck,
                !check.unicodeScalars.contains(where: TokenMask.isHidden),
                !check.contains(where: \.isNewline)
            else { return nil }
            return Missed(check, path: value.object?["path"]?.string)
        }
    }
}

package struct ChecksNote: Sendable, Equatable, StoredValue {
    // The tip of the row's note.
    package var tip: String
    // The places that were refused, as the user knows them ("~/.foo"). The next round of the PR
    // hears of them, so it doesn't try again.
    package var refused: [String]

    // The most lines of the tip before the rest is counted.
    package static let maxLines = 4
    package static let maxTip = 2_000

    package init(tip: String, refused: [String]) {
        self.tip = tip
        self.refused = refused
    }

    // The note of a turn, or nil when every check ran as far as Bifrost can tell. record is nil
    // when Bifrost couldn't read what happened. Then no folder is named, since only the session
    // says so.
    package init?(_ claim: ChecksClaim, record: RoundRecord?, access: RoundAccess, home: String) {
        let places = record?.places ?? []
        var told: Set<RefusedPlace> = []
        var tools: Set<String> = []
        var lines: [String] = []
        for missed in claim.missed {
            let words = missed.check.split { !($0.isLetter || $0.isNumber || $0 == "-") }
            let place = missed.path
                .flatMap { RefusedPlace(refused: $0, access: access, home: home) }
                .flatMap { places.contains($0) ? $0 : nil }
            let tool = access.closedTools.first { words.contains(Substring($0.name)) }
            if let tool, place == nil {
                tools.insert(tool.name)
                lines.append(ChecksTexts.missed(missed.check, tool: tool, home: home))
            } else {
                if let place { told.insert(place) }
                lines.append(ChecksTexts.missed(missed.check, place: place, home: home))
            }
        }
        for tool in access.closedTools
        where !tools.contains(tool.name) && record?.tools.contains(tool.name) == true {
            tools.insert(tool.name)
            lines.append(ChecksTexts.tool(tool, home: home))
        }
        for tool in access.closedTools where record?.others.contains(tool.name) == true {
            tools.insert(tool.name)
            lines.append(ChecksTexts.other(tool, home: home))
        }
        // A login file or a cache that a tool looks for in passing stops nothing by itself, so
        // only a closed folder makes a result doubtful.
        let left = places.filter { $0.kind == .closed && !told.contains($0) }
        if !left.isEmpty, let line = ChecksTexts.doubt(claim.state, left, home: home) {
            lines.append(line)
            told.formUnion(left)
        }
        if lines.isEmpty, claim.state == .blocked { lines.append(ChecksTexts.some) }
        guard !lines.isEmpty else { return nil }
        if lines.count > Self.maxLines {
            let more = lines.count - Self.maxLines
            lines = lines.prefix(Self.maxLines) + [ChecksTexts.more(more)]
        }
        if !tools.isEmpty || told.contains(where: { $0.kind == .closed }) {
            lines.append(ChecksTexts.settings)
        }
        self.init(
            tip: lines.joined(separator: " ").cut(utf16: Self.maxTip),
            refused: told.map { FolderRule.shown($0.path, home: home) }.sorted())
    }

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let fields = value.object, let tip = fields["tip"]?.string, !tip.isEmpty,
            tip.utf16.count <= Self.maxTip
        else { return nil }
        self.init(tip: tip, refused: fields["refused"]?.array?.compactMap(\.string) ?? [])
    }

    package var stored: JSONValue {
        ["tip": .string(tip), "refused": .array(refused.map(JSONValue.string))]
    }
}

package enum ChecksTexts {
    package static let label = "Checks incomplete"
    static let some = "Some checks couldn't run."
    static let settings = "You can open a folder in Settings > Reviews."

    static func missed(_ check: String, place: RefusedPlace?, home: String) -> String {
        guard let place else { return "\"\(check)\" couldn't run." }
        let path = FolderRule.shown(place.path, home: home)
        let why =
            switch place.kind {
            case .closed: "\(path) is closed to rounds"
            case .written: "a round can't write to \(path)"
            case .secret: "\(path) always stays closed"
            }
        return "\"\(check)\" couldn't run, as \(why)."
    }

    static func missed(_ check: String, tool: ClosedTool, home: String) -> String {
        "\"\(check)\" couldn't run, as \(self.why(tool, home))."
    }

    static func tool(_ tool: ClosedTool, home: String) -> String {
        "\(self.why(tool, home)), so it couldn't run."
    }

    static func other(_ tool: ClosedTool, home: String) -> String {
        "\(self.why(tool, home)), so the checks may have run with another version of it."
    }

    private static func why(_ tool: ClosedTool, _ home: String) -> String {
        "\(tool.name) is in \(FolderRule.shown(tool.folder, home: home)), which is closed to rounds"
    }

    // A folder was refused and the session didn't say so. nil when it ran no check.
    static func doubt(_ state: ChecksState?, _ places: [RefusedPlace], home: String) -> String? {
        let names = places.map { FolderRule.shown($0.path, home: home) }
        let shown = names.prefix(3).joined(separator: ", ")
        let was = names.count == 1 ? "was" : "were"
        switch state {
        case .passed:
            return "\(shown) \(was) closed while the checks ran, so don't rely on them."
        case .failed:
            return "The checks failed while \(shown) \(was) closed, so it may not be the code."
        case .blocked:
            return "Some checks couldn't run while \(shown) \(was) closed."
        case ChecksState.none?, nil:
            return nil
        }
    }

    static func more(_ count: Int) -> String {
        "\(count) more \(count == 1 ? "check" : "checks") couldn't run."
    }
}
