// The files and folders that Claude Code protects
// (https://code.claude.com/docs/en/permission-modes, "Protected paths"). The session of a round
// runs with --restricted, so it asks a person before it writes one. Nobody can answer that in a
// round, so the input names them (RequestInput, CIInput) and the session leaves such a change to
// the user, instead of losing the whole round to the question. It's a copy of a list that changes
// with Claude Code, so check it when ClaudeVersionCheck's minimum goes up. A name that's missing
// here ends the round as before, with RoundFailure.blocked.
enum ProtectedPaths {
    // A folder ends with "/".
    static let all = folders.map { $0 + "/" } + files

    private static let folders = [
        ".git", ".config/git", ".vscode", ".idea", ".husky", ".cargo", ".devcontainer", ".yarn",
        ".mvn", ".claude",
    ]

    private static let files = [
        ".gitconfig", ".gitmodules", ".bashrc", ".bash_profile", ".bash_login", ".bash_aliases",
        ".bash_logout", ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".zlogout", ".profile",
        ".envrc", ".npmrc", ".yarnrc", ".yarnrc.yml", ".pnp.cjs", ".pnp.loader.mjs",
        ".pnpmfile.cjs", "bunfig.toml", ".bunfig.toml", ".bazelrc", ".bazelversion", ".bazeliskrc",
        ".pre-commit-config.yaml", "lefthook.yml", "lefthook.yaml", ".lefthook.yml",
        ".lefthook.yaml", "gradle-wrapper.properties", "maven-wrapper.properties",
        ".devcontainer.json", ".ripgreprc", "pyrightconfig.json", ".mcp.json", ".claude.json",
    ]
}
