// What the sandbox refused in one turn, from Claude Code's own record of the session
// (docs/behaviour/reviews.md, "Checks that couldn't run"). The round's result says what couldn't
// run, and this is the second witness, so a person never opens a folder on a session's word alone.
// It's evidence and not proof: a project's own program can print a line that looks like a refusal.
// So it only ever adds a note for the user, and nothing here opens a folder.
import BifrostFoundation
import Foundation

// A place in the home that a command couldn't use.
package struct RefusedPlace: Sendable, Hashable {
    package enum Kind: String, Sendable, Hashable {
        // Closed to reading. The user can open it.
        case closed
        // A cache, a place where a tool keeps its state, or a folder that's open for reading only:
        // opening it wouldn't help. mise tries to write its state each time it starts.
        case written
        // It holds logins, so it stays closed whatever the user adds.
        case secret
    }

    // The absolute path of the folder to name.
    package var path: String
    package var kind: Kind

    package init(_ path: String, _ kind: Kind) {
        self.path = path
        self.kind = kind
    }

    // The place of a path that was refused, or nil when it says nothing: a path outside the home,
    // the home itself, Claude Code's folder, or Bifrost's own folders. In a hidden folder or below
    // Library the whole folder of the tool is named, since a tool needs more than one file of it,
    // and anywhere else only the folder that holds the file.
    package init?(refused path: String, access: RoundAccess, home: String) {
        guard let path = FolderRule.path(path, home: home), path != home,
            FolderRule.isInside(path, home), !FolderRule.hasPattern(path)
        else { return nil }
        func inside(_ place: String) -> Bool { FolderRule.isInside(path, home + "/" + place) }
        if inside(SecretPath.bifrost.rawValue) || inside(".claude") || inside(".claude.json") {
            return nil
        }
        if let secret = SecretPath.allCases.first(where: { inside($0.rawValue) }) {
            self.init(home + "/" + secret.rawValue, .secret)
            return
        }
        if let open = access.folders.first(where: { FolderRule.isInside(path, $0) }) {
            self.init(open, .written)
            return
        }
        let parts = path.dropFirst(home.count + 1).split(separator: "/")
        let steps = parts.indices.map { home + "/" + parts[...$0].joined(separator: "/") }
        let narrow = steps.filter { FolderRule.refusal($0, home: home) == nil }
        guard let first = narrow.first, let last = narrow.last else { return nil }
        if inside("Library/Caches") || inside(".cache") || inside(".local/state") {
            self.init(first, .written)
        } else if parts[0].hasPrefix(".") || inside("Library") {
            self.init(first, .closed)
        } else {
            self.init(narrow.count > 1 ? narrow[narrow.count - 2] : last, .closed)
        }
    }
}

extension RefusedPlace: StoredValue {
    // True while a round still can't use the place: the user can have opened a closed one.
    package func isStillClosed(_ access: RoundAccess) -> Bool {
        kind != .closed || !access.folders.contains { FolderRule.isInside(path, $0) }
    }

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let path = value.object?["path"]?.string, path.hasPrefix("/"),
            let kind = value.object?["kind"]?.string.flatMap(Kind.init(rawValue:))
        else { return nil }
        self.init(path, kind)
    }

    package var stored: JSONValue { ["path": .string(path), "kind": .string(kind.rawValue)] }
}

package struct RoundRecord: Sendable, Equatable {
    // The places that a command's output says were refused, in their order, each one time.
    package var places: [RefusedPlace] = []
    // The closed tools (RoundAccess.closedTools) that a command tried.
    package var tools: Set<String> = []
    // The closed tools of which another copy seems to have run: a script runner named one before it
    // started, and nothing refused it.
    package var others: Set<String> = []
    // How the checks went that ran since the last change of a file: passed, failed, notTried when
    // none ran, or unclear.
    package var checks: ChecksProof = .notTried

    package init(
        places: [RefusedPlace] = [], tools: Set<String> = [], others: Set<String> = [],
        checks: ChecksProof = .notTried
    ) {
        self.places = places
        self.tools = tools
        self.others = others
        self.checks = checks
    }

    private static let refusals = ["not permitted", "eperm", "authorization denied"]
    // Claude Code's answer to a command that the settings refuse by its name. It says nothing of
    // the paths in the command.
    private static let denied = "has been denied"
    // Some programs say that a closed file is missing. Node does for a module, for example.
    private static let missing = [
        "not found", "no such file", "enoent", "cannot find", "can't find", "could not find",
    ]

    // Read the lines of the record that follow the prompt of the round, which holds marker (the
    // name of its input file). nil when no line has it, so the record says nothing of this turn.
    // Only the output of a command counts, never the words of the session. exists: whether a path
    // is on the disk, as Bifrost sees it, so a closed file isn't taken for a missing one.
    package init?(
        _ text: String, marker: String, access: RoundAccess, home: String,
        exists: (String) -> Bool
    ) {
        let lines = text.split(separator: "\n")
        guard let start = lines.firstIndex(where: { $0.contains(marker) }) else { return nil }
        let names = Set(access.closedTools.map(\.name))
        let decoder = JSONDecoder()
        var runs = CheckRuns(ownFiles: String(marker.dropFirst("input".count)))
        for line in lines[start...]
        where line.contains("tool_result") || line.contains("tool_use") {
            guard let value = try? decoder.decode(JSONValue.self, from: Data(line.utf8)) else {
                continue
            }
            runs.add(value)
            guard value.object?["type"]?.string == "user" else { continue }
            for output in Self.outputs(value) {
                for line in output.split(whereSeparator: \.isNewline) {
                    add(line, names: names, access: access, home: home, exists: exists)
                }
            }
        }
        checks = runs.proof
    }

    // The texts of the results of the tools in one line of the record.
    private static func outputs(_ value: JSONValue) -> [String] {
        let content = value.object?["message"]?.object?["content"]?.array ?? []
        return content.flatMap { block -> [String] in
            guard let block = block.object, block["type"]?.string == "tool_result" else {
                return []
            }
            return texts(block)
        }
    }

    fileprivate static func texts(_ block: [String: JSONValue]) -> [String] {
        if let text = block["content"]?.string { return [text] }
        return block["content"]?.array?.compactMap { $0.object?["text"]?.string } ?? []
    }

    private mutating func add(
        _ line: Substring, names: Set<String>, access: RoundAccess, home: String,
        exists: (String) -> Bool
    ) {
        let lower = line.lowercased()
        let refused = Self.refusals.contains(where: lower.contains)
        guard
            refused || lower.contains(Self.denied) || Self.missing.contains(where: lower.contains)
        else {
            // npm, yarn and make print a command before they run it.
            let command = lower.drop { " >$+".contains($0) }.prefix { $0 != " " }
            if access.closedTools.contains(where: { $0.hasOtherCopy && $0.name == command }) {
                others.insert(String(command))
            }
            return
        }
        let words = lower.split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        tools.formUnion(names.intersection(words.map(String.init)))
        for path in Self.paths(in: line, home: home) {
            guard let place = RefusedPlace(refused: path, access: access, home: home),
                !places.contains(place),
                refused || (place.kind == .closed && exists(path))
            else { continue }
            places.append(place)
        }
    }

    // The paths of the home in the line. A quoted path ends at its quote. Any other ends at the
    // punctuation after it, and at the first space unless a colon follows, as in
    // "ls: /Users/me/My folder: Operation not permitted".
    static func paths(in line: Substring, home: String) -> [String] {
        let quotes: [Character: Character] = [
            "'": "'", "\"": "\"", "`": "`", "\u{201C}": "\u{201D}", "\u{2018}": "\u{2019}",
        ]
        var found: [String] = []
        var rest = line
        while let at = rest.range(of: home + "/") {
            let tail = rest[at.lowerBound...]
            var end: Substring.Index
            if let open = rest[..<at.lowerBound].last, let close = quotes[open],
                let stop = tail.firstIndex(of: close)
            {
                end = stop
            } else {
                end = tail.firstIndex { ":,;()<>\"'".contains($0) } ?? tail.endIndex
                if end == tail.endIndex || tail[end] != ":" {
                    end = tail[..<end].firstIndex(of: " ") ?? end
                }
            }
            found.append(String(tail[..<end]))
            rest = tail[end...]
        }
        return found
    }
}

// The checks of one turn, from the commands in the record and how each one ended. A change of a
// file starts it again, as a check from before says nothing of the final files.
private struct CheckRuns {
    // The end of the names of the round's own files, whose writes don't count.
    let ownFiles: String
    // The Bash commands with no result yet, by their ID.
    private var waiting: [String: CheckCommand] = [:]
    private var texts: [String: String] = [:]
    // How the last run of each command ended.
    private var ended: [String: ChecksProof] = [:]

    init(ownFiles: String) { self.ownFiles = ownFiles }

    var proof: ChecksProof {
        let all = Set(ended.values)
        if all.isEmpty { return .notTried }
        return all.count == 1 ? all.first ?? .unclear : .unclear
    }

    mutating func add(_ line: JSONValue) {
        for block in line.object?["message"]?.object?["content"]?.array ?? [] {
            guard let block = block.object else { continue }
            switch block["type"]?.string {
            case "tool_use": start(block)
            case "tool_result": end(block)
            default: break
            }
        }
    }

    private mutating func start(_ block: [String: JSONValue]) {
        let input = block["input"]?.object ?? [:]
        switch block["name"]?.string {
        case "Bash":
            guard let id = block["id"]?.string, let text = input["command"]?.string else { return }
            let command = CheckCommand(text)
            guard command.isCheck else { return }
            waiting[id] = command
            texts[id] = text
            // Until its result comes, such as when it goes on in the background.
            ended[text] = .unclear
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            let path = (input["file_path"] ?? input["notebook_path"])?.string ?? ""
            if !path.hasSuffix(ownFiles) { ended = [:] }
        default: break
        }
    }

    private mutating func end(_ block: [String: JSONValue]) {
        guard let id = block["tool_use_id"]?.string, let command = waiting.removeValue(forKey: id),
            let text = texts.removeValue(forKey: id), ended[text] != nil
        else { return }
        let output = RoundRecord.texts(block).joined(separator: "\n")
        if block["is_error"] == true {
            // The result of a command that ran and failed starts with its exit code. Without one it
            // never started, for example since the settings refuse it.
            if !output.hasPrefix("Exit code") {
                ended[text] = nil
            } else if command.showsFailure, !output.contains("timed out") {
                ended[text] = .failed
            }
        } else if command.showsPass, !Self.isInBackground(output) {
            ended[text] = .passed
        }
    }

    private static func isInBackground(_ output: String) -> Bool {
        output.contains("running in background with ID")
            || output.contains("moved to the background")
    }
}
