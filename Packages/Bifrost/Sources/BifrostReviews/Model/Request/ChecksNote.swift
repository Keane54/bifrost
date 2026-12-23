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
    // True when the round has a fix to commit.
    package var hasFix: Bool

    package init(state: ChecksState?, missed: [Missed] = [], hasFix: Bool = false) {
        self.state = state
        self.missed = missed
        self.hasFix = hasFix
    }

    package init(_ data: Data) {
        let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object ?? [:]
        state = fields["checks"]?.string.flatMap(ChecksState.init(rawValue:))
        hasFix = fields["commit"]?.object != nil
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
    // The tip of the row's note, or nil when the row says nothing and only refused is kept.
    package var tip: String?
    // The places that this round or an earlier one was refused and that are still closed. Each
    // later round of the PR hears of them, so it doesn't try again.
    package var refused: [RefusedPlace]

    // The most lines of the tip before the rest is counted.
    package static let maxLines = 4
    package static let maxTip = 2_000
    package static let maxRefused = 20

    package init(tip: String?, refused: [RefusedPlace]) {
        self.tip = tip
        self.refused = refused
    }

    // The note of a turn, or nil when every check ran as far as Bifrost can tell. record is nil
    // when Bifrost couldn't read what happened. before: the places that earlier rounds were
    // refused. The session leaves a check alone that needs one of those, so they name the folder of
    // a check it lists, but they don't make a result doubtful: this time nothing was refused.
    package init?(
        _ claim: ChecksClaim, record: RoundRecord?, access: RoundAccess, home: String,
        before: [RefusedPlace] = []
    ) {
        let places = record?.places ?? []
        let still = before.filter { $0.isStillClosed(access) }
        let known = places + still
        var told: Set<RefusedPlace> = []
        var tools: Set<String> = []
        var lines: [String] = []
        for missed in claim.missed {
            let words = missed.check.split { !($0.isLetter || $0.isNumber || $0 == "-") }
            let place = missed.path.flatMap { FolderRule.path($0, home: home) }
                .flatMap { path in known.first { FolderRule.isInside(path, $0.path) } }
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
        let left = claim.unsaid(places, home: home)
        if !left.isEmpty, let line = ChecksTexts.doubt(claim.state, left, home: home) {
            lines.append(line)
            told.formUnion(left)
        }
        if lines.isEmpty, claim.state == .blocked { lines.append(ChecksTexts.some) }
        if claim.hasFix {
            switch claim.proof(record, access: access, home: home) {
            case .notTried where lines.isEmpty: lines.append(ChecksTexts.notTried)
            case .failed where claim.state == .passed: lines.append(ChecksTexts.failed)
            case .failed where claim.state != .failed: lines.append(ChecksTexts.oneFailed)
            default: break
            }
        }
        let new = told.sorted { $0.path < $1.path }
        let refused = (new + still.filter { !told.contains($0) }).prefix(Self.maxRefused)
        guard !lines.isEmpty else {
            if refused.isEmpty { return nil }
            self.init(tip: nil, refused: Array(refused))
            return
        }
        if lines.count > Self.maxLines {
            let more = lines.count - Self.maxLines
            lines = lines.prefix(Self.maxLines) + [ChecksTexts.more(more)]
        }
        if !tools.isEmpty || told.contains(where: { $0.kind == .closed }) {
            lines.append(ChecksTexts.settings)
        }
        self.init(
            tip: lines.joined(separator: " ").cut(utf16: Self.maxTip),
            refused: Array(refused))
    }

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let fields = value.object else { return nil }
        let tip = fields["tip"]?.string
        let refused = (fields["refused"]?.array ?? []).prefix(Self.maxRefused).compactMap {
            RefusedPlace(stored: $0, dropped: &dropped)
        }
        if let tip, tip.isEmpty || tip.utf16.count > Self.maxTip { return nil }
        if tip == nil, refused.isEmpty { return nil }
        self.init(tip: tip, refused: refused)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = ["refused": .array(refused.map(\.stored))]
        if let tip { fields["tip"] = .string(tip) }
        return .object(fields)
    }
}

extension ChecksClaim {
    // The closed folders that the record shows and that no check in the list names.
    func unsaid(_ places: [RefusedPlace], home: String) -> [RefusedPlace] {
        let said = missed.compactMap { $0.path.flatMap { FolderRule.path($0, home: home) } }
        return places.filter { place in
            place.kind == .closed && !said.contains { FolderRule.isInside($0, place.path) }
        }
    }

    // Whether the fix was tested, by the record first. A closed folder or tool that the session
    // didn't name makes any result doubtful.
    package func proof(_ record: RoundRecord?, access: RoundAccess, home: String) -> ChecksProof {
        let closed = Set(access.closedTools.map(\.name))
        let tools = record.map { !$0.tools.union($0.others).isDisjoint(with: closed) } ?? false
        let isDoubtful = tools || !unsaid(record?.places ?? [], home: home).isEmpty
        let checks = record?.checks ?? .unclear
        if case .failed = checks, !isDoubtful { return checks }
        if isDoubtful || state == .blocked || !missed.isEmpty { return .couldNotRun }
        if case .passed = checks, state != .passed { return .unclear }
        return checks
    }
}

package enum ChecksTexts {
    package static let label = "Checks incomplete"
    static let some = "Some checks couldn't run."
    static let notTried = "No checks ran on this fix."
    static let failed = "A check failed on this fix, although the round said that they passed."
    static let oneFailed = "A check failed on this fix."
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
