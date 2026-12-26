import BifrostFoundation
import Foundation

// Runs the writer (docs/behaviour/daily-update.md, "The writer"). It's a sealed run (SealedAgent),
// as Explain's is: the text goes in on stdin, the answer comes out, and there are no tools, no
// servers and none of the user's settings, instructions or files. So what a ticket or somebody's
// pull request says can end up in a sentence at most.
struct WriterRun: Sendable {
    // The writing gets most of it. Putting a few sentences right is quick, and a draft with plain
    // ones is better than none.
    static let limit = Duration.seconds(100)
    static let fixLimit = Duration.seconds(40)
    static let tooSlow = "It took too long to answer."

    let claude: ClaudeRunner
    // An empty folder of its own, always the same one, as the CLI can remember where it ran. Each
    // run makes it again, so two that can go at the same time need one each.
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
        let outcome = await SealedAgent(claude: claude, directory: path).run(
            text, model: model, limits: .init(timeout: limit, priority: .userInitiated),
            refused: refused)
        if Task.isCancelled { throw .stopped }
        let (result, reply): (ExecResult, SealedOutput.Reply?)
        switch outcome {
        case .stopped: throw .stopped
        case .unknownVersion: throw .claudeFailed(nil)
        case .tooOld(let version): throw .agentTooOld(version.description)
        case .refusedBefore(let version), .notSealed(let version, _):
            throw .notSealed(version.description)
        case .ended(let ended, let answer): (result, reply) = (ended, answer)
        }
        switch result.end {
        case .cancelled: throw .stopped
        case .timedOut: throw .claudeFailed(Self.tooSlow)
        case .overflow: throw .badResult
        default: break
        }
        guard result.succeeded, let reply, !reply.isError else {
            // The CLI's own reason, never the text of a draft.
            let reason = reply.flatMap { $0.isError ? $0.text ?? "" : nil } ?? result.stderr
            let line = TokenMask.mask(reason, secrets: [])
                .split(whereSeparator: \.isNewline).lazy.map { String($0).trimmed() }
                .first { !$0.isEmpty }
            throw .claudeFailed(line.map { String($0.prefix(RunResult.maxReason)) })
        }
        return reply.text ?? ""
    }
}
