// How Bifrost has the CLI answer a text that somebody else may have written, such as a module's
// prompt or the code of a pull request. The arguments are pinned: print mode in safe mode with no
// saved session, no slash commands, no tools, no MCP servers, no settings files, no CLAUDE.md, no
// git details, no hooks, memory or skill shell commands, every file read denied, and a permission
// mode that turns down anything it would have asked about. There's no prompt argument and no input
// file, as the whole text goes on stdin. Module jobs and Explain both run this way.
package enum SealedRun {
    // What the CLI prints: the one result object, or every event with the one that says what the
    // run started with first, which the CLI only gives with --verbose.
    package enum Output: Sendable {
        case result, events

        fileprivate var arguments: [String] {
            switch self {
            case .result: ["--output-format", "json"]
            case .events: ["--output-format", "stream-json", "--verbose"]
            }
        }
    }

    // The CLI reads any file an @path in the prompt names and attaches it, tools or not, so the
    // text could have the model hand back the user's tokens in a form no filter can see. The first
    // variable turns those mentions off, and the Read deny rule in the settings backs it up. It
    // needs ClaudeVersionCheck.mentionsMinimum, so check the version first. The CLI also runs git
    // in its folder and adds the status, recent commits, branch and git user name to the prompt, so
    // the second variable and includeGitInstructions keep that out.
    package static let environment = [
        "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1", "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS": "1",
    ]

    private static let settings =
        #"{"autoMemoryEnabled":false,"disableAllHooks":true,"disableSkillShellExecution":true,"#
        + #""includeGitInstructions":false,"permissions":{"deny":["Read(//**)"]}}"#

    // Each "" is an empty argument, so --tools gets no tools and --setting-sources no sources.
    // The model flag only comes for a model someone picked, so the standard choice runs the
    // CLI's own default. Managed (policy) hooks still run under --safe-mode, by design, as
    // they're an administrator's.
    package static func arguments(_ output: Output, model: ModelChoice) -> [String] {
        var args = [
            "-p", "--safe-mode", "--no-session-persistence", "--disable-slash-commands",
        ]
        args += output.arguments
        args += [
            "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
            "--setting-sources", "", "--settings", settings, "--permission-mode", "dontAsk",
        ]
        if model != .standard { args += ["--model", model.rawValue] }
        return args
    }
}
