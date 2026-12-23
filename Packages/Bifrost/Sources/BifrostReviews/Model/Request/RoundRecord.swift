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
    // How the checks went that ran on the files as they are now.
    package var checks: ChecksProof = .unclear

    package init(
        places: [RefusedPlace] = [], tools: Set<String> = [], others: Set<String> = [],
        checks: ChecksProof = .unclear
    ) {
        self.places = places
        self.tools = tools
        self.others = others
        self.checks = checks
    }

    private static let refusals = ["not permitted", "eperm", "authorization denied"]
    // Claude Code's answer to a command that the settings refuse by its name. It says nothing of
    // the paths in the command.
    fileprivate static let denied = "has been denied"
    // Some programs say that a closed file is missing. Node does for a module, for example.
    private static let missing = [
        "not found", "no such file", "enoent", "cannot find", "can't find", "could not find",
    ]

    // Read the lines of the record that follow the prompt of the round, which holds marker (the
    // name of its input file). nil when no line has it, so the record says nothing of this turn.
    // Only the output of a command counts, never the words of the session. exists: whether a path
    // is on the disk, as Bifrost sees it, so a closed file isn't taken for a missing one. fix: what
    // the checks are compared with, or nil to leave them unclear.
    package init?(
        _ text: String, marker: String, access: RoundAccess, home: String, fix: CheckedFix? = nil,
        exists: (String) -> Bool
    ) {
        let lines = text.split(separator: "\n")
        guard let start = lines.firstIndex(where: { $0.contains(marker) }) else { return nil }
        let names = Set(access.closedTools.map(\.name))
        let decoder = JSONDecoder()
        var runs = fix.map {
            CheckRuns(fix: $0, ownFiles: String(marker.dropFirst("input".count)))
        }
        // mise can't write its state at any start, and that stops nothing.
        let harmless = RefusedPlace(home + "/.local/state", .written)
        func isRefused(_ output: String) -> Bool {
            var own = RoundRecord()
            for line in output.split(whereSeparator: \.isNewline) {
                own.add(line, names: names, access: access, home: home, exists: exists)
            }
            return !own.tools.isEmpty || own.places.contains { $0 != harmless }
        }
        for line in lines[start...]
        where line.contains("tool_result") || line.contains("tool_use") {
            guard let value = try? decoder.decode(JSONValue.self, from: Data(line.utf8)) else {
                runs?.addBroken()
                continue
            }
            runs?.add(value, isRefused: isRefused)
            guard value.object?["type"]?.string == "user" else { continue }
            for output in Self.outputs(value) {
                for line in output.split(whereSeparator: \.isNewline) {
                    add(line, names: names, access: access, home: home, exists: exists)
                }
            }
        }
        checks = runs?.proof ?? .unclear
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

// The checks of one turn, from the commands in the record and how each one ended. Whatever it
// doesn't know makes the answer unclear.
private struct CheckRuns {
    let fix: CheckedFix
    // The end of the names of the round's own files, whose writes don't count.
    let ownFiles: String

    private struct Run {
        var name: String?
        // When its result came, or nil without one.
        var at: Date?
        var end = ChecksProof.unclear
    }

    // The checks with no result yet, by the ID of their call, with their place in runs.
    private var waiting: [String: (command: CheckCommand, key: String)] = [:]
    // The last run of each command, by its text and its folder.
    private var runs: [String: Run] = [:]
    private var order: [String] = []
    private var sawCheck = false
    // True when something can have run or changed files that Bifrost can't see.
    private var sawMore = false
    // The write of the round's own result file. Without it the record stops too early, or it has
    // another form than Bifrost knows.
    private var sawResult = false
    private var isBroken = false

    init(fix: CheckedFix, ownFiles: String) {
        self.fix = fix
        self.ownFiles = ownFiles
    }

    var proof: ChecksProof {
        guard sawResult, !isBroken else { return .unclear }
        guard sawCheck else { return sawMore ? .unclear : .notTried }
        guard let changed = fix.changed else { return .unclear }
        let last = order.compactMap { runs[$0] }
        // A check that ended before the last change says nothing of the files as they are now.
        let fresh = last.filter { $0.at.map { $0 > changed } ?? true }
        let failed = fresh.filter { $0.end == .failed([]) }
        if !failed.isEmpty { return .failed(failed.compactMap(\.name)) }
        if fresh.contains(where: { $0.end == .couldNotRun }) { return .couldNotRun }
        let passed = fresh.filter { $0.end == .passed([]) }.compactMap(\.name)
        return passed.isEmpty || passed.count < fresh.count ? .unclear : .passed(passed)
    }

    mutating func addBroken() { isBroken = true }

    // isRefused: whether the output shows something that the sandbox refused.
    mutating func add(_ line: JSONValue, isRefused: (String) -> Bool) {
        guard let line = line.object, let type = line["type"]?.string else { return }
        for block in line["message"]?.object?["content"]?.array ?? [] {
            guard let block = block.object else { continue }
            switch (type, block["type"]?.string) {
            case ("assistant", "tool_use"): start(block, in: line["cwd"]?.string)
            case ("user", "tool_result"):
                end(block, at: line["timestamp"]?.string.flatMap(Self.time), isRefused: isRefused)
            default: break
            }
        }
    }

    // The tools that change no file and run nothing.
    private static let reading: Set<String> = [
        "Read", "Grep", "Glob", "LS", "Skill", "ToolSearch", "TodoWrite", "TaskCreate",
        "TaskUpdate", "TaskList", "TaskGet", "BashOutput", "TaskOutput",
    ]

    private mutating func start(_ block: [String: JSONValue], in folder: String?) {
        let input = block["input"]?.object ?? [:]
        let tool = block["name"]?.string ?? ""
        if Self.reading.contains(tool) { return }
        guard tool == "Bash", let id = block["id"]?.string, let text = input["command"]?.string
        else {
            let path = input["file_path"]?.string ?? ""
            if ["Edit", "Write"].contains(tool), path.hasSuffix(ownFiles) {
                if path.hasSuffix("/result" + ownFiles) { sawResult = true }
                return
            }
            if !["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(tool) { sawMore = true }
            runs = [:]
            return
        }
        let command = CheckCommand(text)
        guard command.isCheck else {
            if command.mayRunMore { sawMore = true }
            return
        }
        sawCheck = true
        let key = (folder ?? "") + "\n" + text
        order.removeAll { $0 == key }
        order.append(key)
        // Until its result comes, the run is unclear, and so is one that goes on in the background
        // or that ran outside the worktree.
        runs[key] = Run()
        guard let folder, FolderRule.isInside(folder, fix.worktree),
            input["run_in_background"].map({ $0 == false }) ?? true
        else { return }
        let name = fix.name(text, in: folder)
        runs[key] = Run(name: name)
        waiting[id] = (command, key)
    }

    private mutating func end(
        _ block: [String: JSONValue], at time: Date?, isRefused: (String) -> Bool
    ) {
        guard let id = block["tool_use_id"]?.string,
            let (command, key) = waiting.removeValue(forKey: id), var run = runs[key]
        else { return }
        // Without a time nobody can say which files it ran on, so it stays unclear.
        guard let time else { return }
        run.at = time
        run.end = Self.ending(
            of: command, isError: block["is_error"],
            output: RoundRecord.texts(block).joined(separator: "\n"), isRefused: isRefused)
        runs[key] = run
    }

    private static func ending(
        of command: CheckCommand, isError: JSONValue?, output: String,
        isRefused: (String) -> Bool
    ) -> ChecksProof {
        // The result of a command that ran and failed starts with "Exit code 1".
        let code = output.prefixMatch(of: /Exit code (\d+)/).flatMap { Int($0.1) }
        if isError == false {
            let goesOn = ["running in background with ID", "moved to the background"]
            let isDone = code == nil && !goesOn.contains(where: output.contains)
            return isDone && command.showsPass ? .passed([]) : .unclear
        }
        guard isError == true else { return .unclear }
        guard let code else {
            return output.contains(RoundRecord.denied) ? .couldNotRun : .unclear
        }
        // The shell can't find the program or start it, or a "cd" before the check failed.
        let first = output.split(whereSeparator: \.isNewline).dropFirst().first ?? ""
        if code == 126 || code == 127 || first.contains(/\bcd:/) || isRefused(output) {
            return .couldNotRun
        }
        // Above 128 a signal ended it, such as at Claude Code's time limit. A check with no network
        // or no access can have failed for want of it, or for a fault in the code.
        return command.showsFailure && code < 128 && !output.contains("timed out")
            && !lacksAccess(output) ? .failed([]) : .unclear
    }

    // What Claude Code's sandbox and the usual tools print without a network or without access.
    private static let accessWords = [
        "connection blocked by network allowlist", "response 403", "could not resolve host",
        "network is unreachable", "operation not permitted",
    ]
    private static let accessCodes = ["ENOTFOUND", "EAI_AGAIN", "EPERM"]

    // mise's complaint about its own state comes at every start, so its line doesn't count.
    private static func lacksAccess(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { line in
            guard !line.contains("/.local/state/") else { return false }
            let lower = line.lowercased()
            return accessWords.contains(where: lower.contains)
                || accessCodes.contains(where: line.contains)
        }
    }

    private static func time(_ text: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }
}
