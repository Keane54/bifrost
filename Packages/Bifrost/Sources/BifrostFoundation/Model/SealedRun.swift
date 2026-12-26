// How Bifrost has the CLI answer a text that somebody else may have written, such as a module's
// prompt or the code of a pull request. The arguments are pinned: print mode in safe mode with no
// saved session, no slash commands, no tools, no MCP servers, no settings files, no CLAUDE.md, no
// git details, no hooks, memory or skill shell commands, every file read denied, and a permission
// mode that turns down anything it would have asked about. There's no prompt argument and no input
// file, as the whole text goes on stdin. SealedAgent starts it, for Explain, the writer of the
// Daily update and the module jobs.
package enum SealedRun {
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
    // It prints every event, so the first one says what the run started with (SealedOutput), which
    // the CLI only gives with --verbose. The model flag only comes for a model someone picked, so
    // the standard choice runs the CLI's own default. Managed (policy) hooks still run under
    // --safe-mode, by design, as they're an administrator's.
    package static func arguments(model: ModelChoice) -> [String] {
        var args = [
            "-p", "--safe-mode", "--no-session-persistence", "--disable-slash-commands",
            "--output-format", "stream-json", "--verbose",
            "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
            "--setting-sources", "", "--settings", settings, "--permission-mode", "dontAsk",
        ]
        if model != .standard { args += ["--model", model.rawValue] }
        return args
    }
}
