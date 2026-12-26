// What every sealed run starts with, byte for byte: Explain, the writer of the Daily update and the
// module jobs.
import BifrostFoundation
import BifrostTestSupport
import Testing

@Suite("Sealed runs")
struct SealedRunTests {
    @Test func theArgumentsAreExactlyThese() {
        let pinned = [
            "-p", "--safe-mode", "--no-session-persistence", "--disable-slash-commands",
            "--output-format", "stream-json", "--verbose", "--tools", "", "--strict-mcp-config",
            "--mcp-config", #"{"mcpServers":{}}"#, "--setting-sources", "", "--settings",
            #"{"autoMemoryEnabled":false,"disableAllHooks":true,"#
                + #""disableSkillShellExecution":true,"includeGitInstructions":false,"#
                + #""permissions":{"deny":["Read(//**)"]}}"#,
            "--permission-mode", "dontAsk",
        ]
        expectEqual(SealedRun.arguments(model: .standard), pinned)
        expectEqual(SealedRun.arguments(model: .opus), pinned + ["--model", "opus"])
        expectEqual(SealedRun.arguments(model: .haiku), pinned + ["--model", "haiku"])
    }

    // An @path in the text would have the CLI attach that file, and the folder it runs in would
    // give it git details, so both are off.
    @Test func theEnvironmentTurnsFileMentionsAndGitOff() {
        expectEqual(
            SealedRun.environment,
            [
                "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1",
                "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS": "1",
            ])
    }
}
