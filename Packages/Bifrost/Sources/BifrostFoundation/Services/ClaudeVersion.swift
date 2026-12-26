import Foundation

// The result of the version check of Claude Code.
package struct ClaudeVersionCheck: Sendable, Equatable {
    // Bifrost needs this version of Claude Code or a later version. Settings > General and
    // Live details in Settings show a notice for an older version.
    package static let appMinimum: ClaudeCodeVersion = "2.1.299"
    // Live details needs this version of Claude Code or a later one. It's the first with every
    // event the mod hooks (tool.run, session.state and agent.report came last), and an older one
    // refuses the whole mod for a single name it doesn't know. scripts/test-live-mod.ts has the
    // names, so a new event there means a look at this number.
    package static let liveMinimum: ClaudeCodeVersion = "2.1.329"
    // The first version that knows the variable of ClaudeRunner.printEnvironment, by Claude
    // Code's documentation. An older one ignores it without a word, so a print run with somebody
    // else's text in its prompt needs this version or a later one.
    package static let mentionsMinimum: ClaudeCodeVersion = "2.1.299"

    // The version that claude gave, or nil when the run failed or its output has no version.
    package var version: ClaudeCodeVersion?
    // True when the version is the minimum or a later version.
    package var ok: Bool
    package var minimum: ClaudeCodeVersion
    // True when there's no claude to ask. With no version and this false, claude is there but its
    // version couldn't be read.
    package var missing: Bool

    package init(
        version: ClaudeCodeVersion?, ok: Bool, minimum: ClaudeCodeVersion, missing: Bool = false
    ) {
        self.version = version
        self.ok = ok
        self.minimum = minimum
        self.missing = missing
    }
}

// The version check of Claude Code: it runs claude --version and compares the version with the
// minimum of the feature.
package enum ClaudeVersion {
    static let timeout = Duration.seconds(5)

    // Run claude --version, with a time limit of 5 s. A run that does not end with code 0 gives
    // no version, and no version is never ok. A version manager can pick a claude by the folder,
    // so a job that depends on the version gives the folder that it runs in.
    @concurrent package static func check(
        _ claude: ClaudeRunner, minimum: ClaudeCodeVersion, directory: String? = nil
    ) async -> ClaudeVersionCheck {
        let result = await claude.run(["--version"], directory: directory, timeout: timeout)
        let version = result.succeeded ? ClaudeCodeVersion(printedIn: result.stdout) : nil
        return ClaudeVersionCheck(
            version: version, ok: version.map { $0 >= minimum } ?? false, minimum: minimum,
            missing: result.end == .notStarted)
    }
}
