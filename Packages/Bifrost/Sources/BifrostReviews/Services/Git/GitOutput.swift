// What git said, in the forms that all of Reviews reads: why a command failed, and which files a
// status lists.
import BifrostFoundation
import Foundation

extension ExecResult {
    // The reason of a failed git command, at most 200 characters: the first line that git calls an
    // error, as a warning can come before it, or else the first line of all. An option that an old
    // git doesn't know says how old that git is, and a commit with nobody to make it what to set.
    var gitReason: String {
        switch end {
        case .timedOut: return "git took too long."
        case .overflow: return "git gave too much output."
        case .cancelled: return "Bifrost stopped git."
        case .exited, .notStarted, .signal: break
        }
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmed() }
        let error = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
        if ["merge-base", "source"].contains(where: {
            error?.hasPrefix("error: unknown option `\($0)=") == true
        }) {
            return RepoGit.tooOld + "."
        }
        if error?.hasSuffix("auto-detection is disabled") == true { return RepoGit.noIdentity }
        if let line = error ?? lines.first(where: { !$0.isEmpty }) {
            return String(line.prefix(200))
        }
        if case .exited(let code) = end { return "git stopped with exit code \(code)." }
        return "git didn't finish."
    }
}

enum GitStatus {
    // The path of each entry of the output of git status (GitCommand.status). Each entry is
    // "XY <path>": two letters of state, a space and the path. The prefix is three bytes. It is
    // not three Characters: a combining mark at the start of a path joins the space in one
    // Character.
    static func paths(_ output: String) -> Set<String> {
        let entries = output.utf8.split(separator: 0).filter { $0.count > 3 }
        return Set(entries.map { String(decoding: $0.dropFirst(3), as: UTF8.self) })
    }

    // The files among them that differ only from the index: " M", with nothing staged.
    static func edited(_ output: String) -> [String] {
        output.utf8.split(separator: 0).filter { $0.starts(with: " M ".utf8) }
            .map { String(decoding: $0.dropFirst(3), as: UTF8.self) }
    }
}
