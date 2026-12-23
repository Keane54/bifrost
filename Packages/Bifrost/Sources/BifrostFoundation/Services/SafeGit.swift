// What every git that Bifrost runs by itself has in common, whoever owns the repository: none of
// its hooks or file monitors run, and no variable of the env points git somewhere else.
package enum SafeGit {
    package static let config = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]

    // The GIT_ variables that stay. A test home sets them, so that git reads no config of the
    // user. Each other one goes, because it can point git at another repository, index or object
    // folder, add config, change the programs of git, or write a trace.
    private static let keptVariables: Set = ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM"]

    // git asks nobody for a password.
    package static func environment(
        from base: [String: String], adding extra: [String: String] = [:]
    ) -> [String: String] {
        base.filter { name, _ in !name.hasPrefix("GIT_") || keptVariables.contains(name) }
            .merging(["GIT_TERMINAL_PROMPT": "0"]) { _, fixed in fixed }
            .merging(extra) { _, fixed in fixed }
    }
}
