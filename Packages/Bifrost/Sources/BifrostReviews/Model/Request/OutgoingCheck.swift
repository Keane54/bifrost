// The last look at what a round is about to send without the user seeing it (docs/behaviour/
// reviews.md, "The check on what goes out"): a reply, a commit message, or the lines a fix or a
// merge adds. It looks for the known forms of tokens, the values of the variables that the round
// didn't get, and a path in the home folder. It's one more layer behind the closed folders and
// not a promise: text that's reworded, encoded or split up gets past it, and a test with a
// made-up token can trip it. So a hit only makes the user look first.
import BifrostFoundation
import Foundation

package struct OutgoingCheck: Sendable {
    // What a text may hold. Its words never repeat the text itself.
    package enum Hit: String, Sendable, Equatable {
        case token
        case variable
        case homePath
        // Bifrost couldn't read the lines of the change, so it can't tell.
        case unread

        // The words after "may contain".
        package var words: String {
            switch self {
            case .token: "a token"
            case .variable: "a secret from your environment"
            case .homePath: "a path in your home folder"
            case .unread: "something Bifrost couldn't check"
            }
        }
    }

    private let secrets: [String]
    private let homes: [String]

    // environment: the one the sessions start with. homes: the home folder, by each path it has.
    package init(environment: [String: String], homes: [String]) {
        secrets = SecretVariables.of(environment).values.sorted()
        self.homes = Set(homes).filter { $0.count > 1 }.sorted()
    }

    package func hit(_ text: String) -> Hit? {
        if TokenMask.holdsToken(text) { return .token }
        if TokenMask.holds(text, secrets: secrets) { return .variable }
        return homes.contains(where: { Self.names($0, in: text) }) ? .homePath : nil
    }

    // The first hit of the lines that a patch adds, with the names of new files.
    package func hit(patch: String) -> Hit? {
        hit(
            Self.lines(patch).filter { $0.starts(with: "+".utf8) }
                .map { Self.text($0.dropFirst()) }.joined(separator: "\n"))
    }

    // The same for a patch that git may not have given: nobody has looked at those lines.
    package func hit(read patch: String?) -> Hit? {
        guard let patch else { return .unread }
        return hit(patch: patch)
    }

    // The first file of a merge's patch (git diff-tree --cc) with a hit in the lines that neither
    // side had, which git marks with "++". The lines of a file go together, as a key block runs
    // over more than one, and the line with the file's name is among them.
    package func hit(merge patch: String) -> (hit: Hit, path: String)? {
        var files: [(path: String, lines: [String])] = [("", [])]
        for part in Self.lines(patch) {
            if part.starts(with: "diff --cc ".utf8) {
                files.append((Self.text(part.dropFirst("diff --cc ".utf8.count)), []))
            } else if part.starts(with: "++".utf8) {
                files[files.count - 1].lines.append(Self.text(part.dropFirst(2)))
            }
        }
        for file in files {
            if let hit = hit(file.lines.joined(separator: "\n")) { return (hit, file.path) }
        }
        return nil
    }

    // The lines of a patch by its bytes, as git writes them. "\r\n" is one Character, and so is a
    // plus with a combining mark behind it, so by Characters an added line could be missed.
    private static func lines(_ patch: String) -> [Substring.UTF8View] {
        patch.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    }

    private static func text(_ line: Substring.UTF8View) -> String {
        String(Substring(line))
    }

    // True when the text has the home folder as a path of its own or the start of a longer one,
    // so /Users/me doesn't match /Users/meg.
    private static func names(_ home: String, in text: String) -> Bool {
        var rest = text[...]
        while let at = rest.range(of: home) {
            guard let next = rest[at.upperBound...].first else { return true }
            if !(next.isLetter || next.isNumber || next == "_" || next == "-") { return true }
            rest = rest[at.upperBound...]
        }
        return false
    }
}
