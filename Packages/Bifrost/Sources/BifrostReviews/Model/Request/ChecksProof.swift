// Whether a fix of a round was really tested (docs/behaviour/reviews.md, "Was the fix tested").
// The session says how its checks went, and Claude Code's own record shows which commands ran and
// how they ended. The record counts for more, so a fix is only called tested when both agree.
import Foundation

package enum ChecksProof: String, Sendable, Equatable {
    case passed
    // A check ran and failed.
    case failed
    // A check couldn't run, so whatever did run isn't the whole answer.
    case couldNotRun
    // No check ran on the final files.
    case notTried
    // Bifrost couldn't read the record, or a command that hides how its check ended.
    case unclear

    // refused: the record shows a closed folder or a closed tool that the session didn't name.
    package init(_ claim: ChecksClaim, record: RoundRecord?, refused: Bool) {
        switch claim.state {
        case nil: self = .unclear
        case ChecksState.none?: self = .notTried
        case .blocked?: self = .couldNotRun
        case .passed?:
            if refused || !claim.missed.isEmpty {
                self = .couldNotRun
            } else {
                self = record?.checks ?? .unclear
            }
        case .failed?:
            if refused {
                self = .couldNotRun
            } else {
                self = record?.checks == .notTried ? .notTried : .failed
            }
        }
    }
}

// One Bash command of the session: whether it runs a check of the project, and whether its exit
// code tells how the check went. It splits the command the way a shell does, near enough: anything
// odd makes the answer unclear, and never passed.
package struct CheckCommand: Sendable, Equatable {
    // True when a part of the command is more than looking at files, git or a version.
    package private(set) var isCheck = false
    // True when a good exit code means that each check in the command passed.
    package private(set) var showsPass = false
    // True when a bad exit code can only come from the check at the end.
    package private(set) var showsFailure = false

    package init(_ text: String) {
        let parts = Self.parts(text)
        guard let first = parts.firstIndex(where: { Self.isCheck($0.words) }) else { return }
        isCheck = true
        let plain = !text.contains("<<") && !parts.contains { Self.hidesResult($0.words) }
        let pipesTell = text.contains("pipefail")
        showsPass =
            plain
            && parts[first...].dropLast().allSatisfy {
                $0.end == "&&" || (pipesTell && $0.end == "|")
            } && ["", ";", "\n"].contains(parts.last?.end)
        showsFailure = showsPass && first == parts.count - 1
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

    // The parts of the command, each with its words, without its quotes and without where its
    // output goes.
    private static func parts(_ text: String) -> [Part] {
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
        return parts
    }
}
