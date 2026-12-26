// The env of a child process. The child processes must not see the terminal or the Claude Code
// session that started Bifrost. Claude Code changes its behaviour when it sees these variables.
// When Bifrost starts from Finder, its env does not have these variables. The child env must be
// the same in development.
//
// A CLAUDE_CODE_ variable can also be a setting from the start files of the user's shell, such as
// the provider or a sign-in token, and every run needs those. So make only drops the names that
// mark a session, and ofApp drops them all from the env of the app itself, where nothing tells a
// setting from a session's own.
package enum ChildEnvironment {
    static let removedKeys: Set<String> = [
        "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_CHILD_SESSION",
        "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_SESSION_KIND",
        "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID",
    ]

    static func isRemoved(_ key: String) -> Bool {
        removedKeys.contains(key) || key.hasPrefix("WARP_")
    }

    // The env of the app for the runs of claude, when it isn't the login shell that gives one.
    package static func ofApp(_ source: [String: String]) -> [String: String] {
        source.filter { key, _ in !key.hasPrefix("CLAUDE_CODE_") }
    }

    // Make the env for a child process from the source env. Remove the variables above. Keep all
    // other variables, for example HOME, PATH and LANG. For a PTY, set TERM and COLORTERM for the
    // terminal view.
    package static func make(from source: [String: String], pty: Bool) -> [String: String] {
        var env = source.filter { key, _ in !isRemoved(key) }
        if pty {
            env["TERM"] = "xterm-256color"
            env["COLORTERM"] = "truecolor"
        }
        return env
    }
}
