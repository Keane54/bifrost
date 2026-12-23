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
        hit(Self.added(patch, marks: "+"))
    }

    // The same for a patch that git may not have given: nobody has looked at those lines.
    package func hit(read patch: String?) -> Hit? {
        guard let patch else { return .unread }
        return hit(patch: patch)
    }

    // The first file of a merge's patch (git diff-tree --cc) with a hit in a line that neither
    // side had, which git marks with "++".
    package func hit(merge patch: String) -> (hit: Hit, path: String)? {
        var file = ""
        for part in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if part.hasPrefix("diff --cc ") {
                file = String(part.dropFirst("diff --cc ".count))
            } else if part.hasPrefix("++"), !part.hasPrefix("+++ "), let hit = hit(String(part)) {
                return (hit, file)
            }
        }
        // A key block runs over more than one line.
        return hit(Self.added(patch, marks: "++")).map { ($0, file) }
    }

    private static func added(_ patch: String, marks: String) -> String {
        patch.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.hasPrefix(marks) }.map { $0.dropFirst(marks.count) }
            .joined(separator: "\n")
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

extension OutgoingCheck {
    // What the check finds in the message of a held change or in the lines it adds.
    func hit(_ change: HeldChange, of pr: PRKey, in repos: RepoStore) async -> Hit? {
        await hit(
            change.commit, from: change.base, paths: change.paths, message: change.message, of: pr,
            in: repos)
    }

    // The same for a commit on the base.
    func hit(
        _ commit: CommitID, from base: CommitID, paths: [String], message: String, of pr: PRKey,
        in repos: RepoStore
    ) async -> Hit? {
        if let hit = hit(message) { return hit }
        let patch = try? await repos.diff(pr.repo, from: base, to: commit, paths: paths)
        return hit(read: patch)
    }
}
