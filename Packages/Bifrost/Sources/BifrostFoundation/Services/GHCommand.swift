import Foundation

// The GitHub CLI (gh) for the Daily update, the Performance panel and Reviews. gh gets the env of
// the claude runs (the login-shell PATH, so the app finds gh as a shell does) with the values
// that keep it from asking a question, printing an update notice or colouring its output (and
// with GH_FORCE_TTY dropped, as it would do the same), and a Bifrost folder as its
// current folder, so gh never reads a repository of the user. The host is always github.com, as
// all links and clones are, so a GH_HOST in the user's shell can't send a write to another server.
// Bifrost reads no token: gh uses its own login. After a cancel, the call ends when gh ended
// (SIGKILL).
package struct GHCommand: Sendable {
    // The time limit of one gh call.
    package static let timeout = Duration.seconds(30)
    // The limit of stdout and of stderr of one gh call, in bytes.
    package static let outputLimit = 1_048_576

    package let path: String
    package let environment: [String: String]
    package let folder: URL
    private let runner: any CommandRunner

    package init(
        path: String, environment: [String: String], folder: URL, runner: any CommandRunner
    ) {
        self.path = path
        var merged = environment.merging(
            [
                "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "CLICOLOR_FORCE": "0",
                "GH_HOST": "github.com",
            ]
        ) { _, fixed in fixed }
        merged["GH_FORCE_TTY"] = nil
        self.environment = merged
        self.folder = folder
        self.runner = runner
    }

    // Run gh with the arguments. input goes to its stdin (nil: an empty, closed stdin). keepsBytes
    // keeps stdout's bytes as they came, for a download that needn't be UTF-8 text.
    package func run(
        _ arguments: [String], input: Data? = nil, timeout: Duration = Self.timeout,
        outputLimit: Int = Self.outputLimit, keepsBytes: Bool = false
    ) async -> ExecResult {
        await runner.run(
            Command(
                path, arguments, directory: folder.path(percentEncoded: false),
                environment: environment, timeout: timeout, outputLimit: outputLimit,
                input: input, waitsForEnd: true, keepsStdoutBytes: keepsBytes))
    }
}
