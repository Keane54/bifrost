import BifrostFoundation
import BifrostSessions
import Foundation

// Runs the writer (docs/behaviour/daily-update.md, "The writer"). It's a sealed run, as Explain's
// is: the text goes in on stdin, the answer comes out, and there are no tools, no servers and none
// of the user's settings, instructions or files. So what a ticket or somebody's pull request says
// can end up in a sentence at most.
struct WriterRun: Sendable {
    // The writing gets most of it. Putting a few sentences right is quick, and a draft with plain
    // ones is better than none.
    static let limit = Duration.seconds(100)
    static let fixLimit = Duration.seconds(40)
    static let tooSlow = "It took too long to answer."

    let claude: ClaudeRunner
    // An empty folder of its own, always the same one, as the CLI can remember where it ran.
    let folder: URL

    // refused is the version that didn't run sealed before. Nothing is sent to that one.
    @concurrent func run(
        _ text: String, model: ModelChoice, refused: String?, limit: Duration = Self.limit
    ) async throws(RunFailure) -> String {
        let folder = folder
        // With no slash at its end, so a link in its place is taken away and never followed.
        let path = folder.path
        do throws(FileError) {
            try await BlockingExecutor.run { () throws(FileError) in
                try? FileManager.default.removeItem(atPath: path)
                try PrivateFolder.make(folder.deletingLastPathComponent())
                try PrivateFolder.make(folder)
            }
        } catch {
            throw .claudeFailed(DailyRunner.notPrepared)
        }
        // An older CLI reads each file that an @path in the text names.
        let check = await ClaudeVersion.check(
            claude, minimum: ClaudeVersionCheck.mentionsMinimum, directory: path)
        if Task.isCancelled { throw .stopped }
        guard let version = check.version else { throw .claudeFailed(nil) }
        guard check.ok else { throw .agentTooOld(version.description) }
        if version.description == refused { throw .notSealed(version.description) }
        let result = await claude.run(
            SealedRun.arguments(.events, model: model), directory: path, timeout: limit,
            waitsForEnd: true, input: Data(text.utf8), priority: .userInitiated,
            extraEnvironment: SealedRun.environment, ownsGroup: true)
        if Task.isCancelled || result.end == .cancelled { throw .stopped }
        let output = SealedOutput(result.stdout)
        // What it wrote with a tool or a server at hand is thrown away. A run that failed before it
        // began says nothing about how it would have started.
        if !output.found.isEmpty || !output.hasStart && result.succeeded {
            throw .notSealed(version.description)
        }
        if result.end == .timedOut { throw .claudeFailed(Self.tooSlow) }
        if result.end == .overflow { throw .badResult }
        guard result.succeeded, let reply = output.reply, !reply.isError else {
            // The CLI's own reason, never the text of a draft.
            let reason = output.reply.flatMap { $0.isError ? $0.text : nil } ?? result.stderr
            let line = TokenMask.mask(reason, secrets: [])
                .split(whereSeparator: \.isNewline).lazy.map { String($0).trimmed() }
                .first { !$0.isEmpty }
            throw .claudeFailed(line.map { String($0.prefix(RunResult.maxReason)) })
        }
        return reply.text
    }
}
