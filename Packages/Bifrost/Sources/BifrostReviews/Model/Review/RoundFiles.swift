// The files of one round in the round folder of a PR (docs/behaviour/reviews.md, "Request
// rounds"). The round folder stays from round to round, because the one session of the PR has it
// as a working folder. So each file name has the round ID: a file of an earlier round, or a late
// write of its session, never counts as a file of this round.
import Foundation

package struct RoundFiles: Sendable, Equatable {
    // The round folder of the PR.
    package let folder: URL
    // The first 12 hex digits of the token of the round. The token is a UUID in lower case. Only
    // its hex digits count, so a name never holds a path character.
    package let id: String

    package init(folder: URL, token: String) {
        self.folder = folder
        id = String(token.filter { $0.isASCII && $0.isHexDigit }.prefix(12))
    }

    // input-<id>.json
    package var input: URL { file("input", "json") }
    // result-<id>.json
    package var result: URL { file("result", "json") }

    // True for the name of a file that Bifrost, or a round for its result or the output of its
    // checks, puts in the input folder of a PR: each name with its own ending and all 12 digits of
    // a round. Any other file there can be one that you asked for, such as input-2.json.
    package static func isOwn(_ name: String) -> Bool {
        if let match = name.wholeMatch(of: /([a-z]+|(?:log|job)-[0-9]+)-[0-9a-f]{12}\.([a-z]+)/) {
            return switch match.2 {
            case "json": ["input", "result", "access", "discussion"].contains(match.1)
            case "md": ["mode", "rules"].contains(match.1)
            case "diff": ["full", "ours", "theirs"].contains(match.1)
            case "txt":
                match.1 == "output" || match.1.hasPrefix("log-") || match.1.hasPrefix("job-")
            default: false
            }
        }
        return [
            "input.json", "result.json", "mode.md", "humanise-rules.md", "full.diff", "since.diff",
            "discussion.json",
        ].contains(name)
    }

    // <stem>-<id>.<ext> in the round folder, for example mode-<id>.md or log-<job>-<id>.txt.
    package func file(_ stem: String, _ ext: String) -> URL {
        folder.appending(path: "\(stem)-\(id).\(ext)", directoryHint: .notDirectory)
    }
}
