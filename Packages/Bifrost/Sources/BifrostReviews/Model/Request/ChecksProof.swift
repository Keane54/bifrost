// Whether a fix of a round was really tested (docs/behaviour/reviews.md, "Was the fix tested").
// The session says how its checks went, and Claude Code's own record shows which commands ran and
// how they ended. Bifrost only calls a fix tested when that record leaves no doubt, and it names
// the command, so the user can judge what it was worth.
import BifrostFoundation
import Foundation

package enum ChecksProof: Sendable, Equatable {
    // The checks that ran on the files as they are now, by their commands. Each one passed.
    // together: the round made other changes too, and the checks ran on all of them at once.
    case passed([String], together: Bool = false)
    // The checks that ran and failed. It's empty when a command can't be shown.
    case failed([String], together: Bool = false)
    case couldNotRun
    case notTried
    case unclear

    // The same answer for a round that made more than one change.
    package var together: ChecksProof {
        switch self {
        case .passed(let names, _): .passed(names, together: true)
        case .failed(let names, _): .failed(names, together: true)
        case .couldNotRun, .notTried, .unclear: self
        }
    }
}

extension ChecksProof: StoredValue {
    package static let maxName = 60
    private static let maxNames = 10

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        let names = (value.object?["names"]?.array ?? []).prefix(Self.maxNames).compactMap(\.string)
        let together = value.object?["together"] == true
        switch value.object?["state"]?.string {
        case "passed" where !names.isEmpty: self = .passed(names, together: together)
        case "failed": self = .failed(names, together: together)
        case "couldNotRun": self = .couldNotRun
        case "notTried": self = .notTried
        case "unclear": self = .unclear
        default: return nil
        }
    }

    package var stored: JSONValue {
        let (state, names, together): (String, [String], Bool) =
            switch self {
            case .passed(let names, let together): ("passed", names, together)
            case .failed(let names, let together): ("failed", names, together)
            case .couldNotRun: ("couldNotRun", [], false)
            case .notTried: ("notTried", [], false)
            case .unclear: ("unclear", [], false)
            }
        var fields: [String: JSONValue] = ["state": .string(state)]
        if together { fields["together"] = true }
        if !names.isEmpty {
            fields["names"] = .array(names.prefix(Self.maxNames).map(JSONValue.string))
        }
        return .object(fields)
    }
}

// The fix that the record of a turn is compared with.
package struct CheckedFix: Sendable {
    // The real path of the PR's worktree.
    package var worktree: String
    // The last change of a changed file in it, or nil when Bifrost can't tell.
    package var changed: Date?
    package var outgoing: OutgoingCheck

    package init(worktree: String, changed: Date?, outgoing: OutgoingCheck) {
        self.worktree = worktree
        self.changed = changed
        self.outgoing = outgoing
    }

    // The command as a card shows it, with the folder when that's below the worktree. nil when it
    // may hold a token or something else private, or can't be shown on one line.
    func name(_ command: String, in folder: String) -> String? {
        var name = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for start in ["cd \(worktree) && ", "cd \"\(worktree)\" && "] where name.hasPrefix(start) {
            name.removeFirst(start.count)
        }
        name = name.replacing(worktree + "/", with: "")
        if folder.count > worktree.count { name += " in " + folder.dropFirst(worktree.count + 1) }
        guard outgoing.hit(name) == nil, outgoing.hit(command) != .token,
            outgoing.hit(command) != .variable,
            !name.unicodeScalars.contains(where: TokenMask.isHidden)
        else { return nil }
        let short = name.cut(utf16: ChecksProof.maxName - 3)
        return short == name ? name : short + "..."
    }
}

// One Bash command of the session: whether it runs a check of the project, and whether its exit
// code tells how the check went. It splits the command the way a shell does, near enough: anything
// odd makes the answer unclear, and never passed.
package struct CheckCommand: Sendable, Equatable {
    // True when a part of the command is more than looking at files, git or a version.
    package private(set) var isCheck = false
    // True when a command that only looks can start another one, such as xargs.
    package private(set) var mayRunMore = false
    // True when a good exit code means that the check at the end, and all before it, passed.
    package private(set) var showsPass = false
    // True when a bad exit code can only come from the check at the end, or from a "cd" before it.
    package private(set) var showsFailure = false

    package init(_ text: String) {
        guard let parts = Self.parts(text) else {
            isCheck = true
            return
        }
        isCheck = parts.contains { Self.isCheck($0.words) }
        mayRunMore = ["$(", "`", "xargs", "-exec", " -e ", " -c "].contains(where: text.contains)
        guard let last = parts.last, Self.isCheck(last.words) else { return }
        showsPass =
            !text.contains("<<") && !parts.contains { Self.hidesResult($0.words) }
            && parts.dropLast().allSatisfy { $0.end == "&&" } && last.end != "&"
        showsFailure =
            showsPass
            && parts.dropLast().allSatisfy { $0.words.count == 2 && $0.words[0] == "cd" }
    }

    // A loop, a condition, or a line for another shell, whose exit code can be anything.
    private static func hidesResult(_ words: [String]) -> Bool {
        if words.contains(where: hiding.contains) { return true }
        guard let at = words.firstIndex(where: { word in
            shells.contains(word.split(separator: "/").last.map(String.init) ?? word)
        }) else { return false }
        return words[at] == "eval"
            || words[(at + 1)...].contains { $0.hasPrefix("-") && $0.contains("c") }
    }

    private struct Part {
        var words: [String]
        // What stands after the part: "&&", "||", "|", ";", a line end, "&" or nothing.
        var end: String
    }

    // The commands that only look, move files about or talk to git. A formatter or a script isn't
    // here, so it counts as a check.
    private static let looking: Set<String> = [
        "[", "awk", "basename", "cat", "cd", "chmod", "column", "command", "cp", "cut", "date",
        "diff", "dirname", "du", "echo", "egrep", "exit", "export", "false", "file", "find", "git",
        "grep", "hash", "head", "jq", "less", "ln", "ls", "mkdir", "mktemp", "mv", "nl", "od",
        "printenv", "printf", "pwd", "read", "readlink", "realpath", "rg", "rm", "sed", "set",
        "shasum", "sleep", "sort", "stat", "tail", "tee", "test", "touch", "tr", "tree", "true",
        "type", "uname", "uniq", "unset", "wait", "wc", "which", "xargs", "xxd",
    ]
    // The words that can stand before the command itself.
    private static let before: Set<String> = [
        "env", "time", "nice", "exec", "then", "do", "else", "!", "{", "if", "while", "until",
    ]
    private static let versions: Set<String> = ["-v", "-V", "--version", "version", "--help", "-h"]
    // The flags that run a line of code from the command itself, which is a look and not a check.
    private static let inline: [String: Set<String>] = [
        "node": ["-e", "-p", "--eval", "--print"], "python": ["-c"], "python3": ["-c"],
        "ruby": ["-e"], "perl": ["-e"], "bun": ["-e"],
    ]
    // The package managers, and what they do that runs nothing of the project.
    private static let managers: Set<String> = [
        "npm", "pnpm", "yarn", "bun", "mise", "gem", "pip", "pip3",
    ]
    private static let managing: Set<String> = [
        "add", "bin", "ci", "config", "current", "i", "info", "install", "list", "ls", "outdated",
        "pkg", "prefix", "root", "show", "view", "where", "which", "why",
    ]
    private static let hiding: Set<String> = ["if", "for", "while", "until", "case", "trap", "!"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "eval"]

    private static func isCheck(_ words: [String]) -> Bool {
        let rest = words.drop { word in
            before.contains(word)
                || word.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*=.*/.dotMatchesNewlines()) != nil
        }
        guard let command = rest.first else { return false }
        let name = command.split(separator: "/").last.map(String.init) ?? command
        let args = Array(rest.dropFirst())
        if looking.contains(name) || ["done", "fi", "}"].contains(name) { return false }
        if args.count == 1, versions.contains(args[0]) { return false }
        if let flags = inline[name], args.contains(where: flags.contains) { return false }
        let verb = args.first { !$0.hasPrefix("-") }
        return !(managers.contains(name) && verb.map(managing.contains) == true)
    }

    // The parts of the command, each with its words, without its quotes and its comments. nil when
    // a quote has no end.
    private static func parts(_ text: String) -> [Part]? {
        var parts: [Part] = []
        var words: [String] = []
        var word = ""
        var quote: Character?
        let all = Array(text)
        var at = 0
        func next(_ step: Int) -> Character? { at + step < all.count ? all[at + step] : nil }
        func endWord() {
            if !word.isEmpty { words.append(word) }
            word = ""
        }
        func endPart(_ end: String) {
            endWord()
            if !words.isEmpty { parts.append(Part(words: words, end: end)) }
            words = []
        }
        while at < all.count {
            let character = all[at]
            if let open = quote {
                if character == open {
                    quote = nil
                } else {
                    word.append(character)
                }
            } else if character == "\\" {
                if let escaped = next(1), escaped != "\n" { word.append(escaped) }
                at += 1
            } else if character == "#", word.isEmpty {
                while let after = next(1), after != "\n" { at += 1 }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "&", at > 0, all[at - 1] == ">" || next(1) == ">" {
                word.append(character)
            } else if character == "&" || character == "|" {
                let double = next(1) == character
                endPart(double ? "\(character)\(character)" : String(character))
                if double || next(1) == "&" { at += 1 }
            } else if character == ";" || character == "\n" {
                endPart(String(character))
            } else if " \t()".contains(character) {
                endWord()
            } else {
                word.append(character)
            }
            at += 1
        }
        endPart("")
        return quote == nil ? parts : nil
    }
}
