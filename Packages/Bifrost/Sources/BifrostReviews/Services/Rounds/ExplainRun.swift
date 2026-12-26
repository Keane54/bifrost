// One run of Explain (docs/behaviour/review-window.md, "Explain"): the request's text goes to the
// CLI in a sealed run (SealedAgent), as a module job's does, and this says what became of it.
import BifrostFoundation
import Foundation

package enum ExplainOutcome: Sendable, Equatable {
    case answer(String)
    case stopped
    // The words for the card.
    case failed(String)
    // The run had something it shouldn't have, so its answer is thrown away. This version isn't
    // used again.
    case notSealed(ClaudeCodeVersion)
}

package struct ExplainRun: Sendable {
    package static let limit = Duration.seconds(120)
    private static let program = AIProvider.current.program
    package static let unsafeText =
        "Couldn\u{2019}t run this safely. Explain is off until you update \(program)."
    static let detailLength = 200

    private let claude: ClaudeRunner
    private let directory: String
    private let log: LogWriter
    static let explaining = LogTask(.github, "Explaining code")

    // The folder is this copy of Bifrost's own and always the same one, as the CLI can remember
    // each folder it ran in. It's emptied before a run. The log is the Event log, and what the
    // agent printed stays in its memory (LogRecord).
    package init(claude: ClaudeRunner, folder: URL, log: LogWriter) {
        self.claude = claude
        // With no slash at its end, so a link in its place is taken away and never followed.
        directory = folder.path
        self.log = log
    }

    // refused is the version that didn't run safely before, and nothing's sent to that one. A
    // cancel kills the CLI and everything in its process group, and comes back once it has gone.
    @concurrent package func run(
        _ request: ExplainRequest, model: ModelChoice, refused: String?
    ) async -> ExplainOutcome {
        do throws(FileError) {
            try await empty()
        } catch {
            return await failed(
                "Couldn\u{2019}t start the agent.", .outside, "Its folder couldn't be made ready.",
                detail: error.message)
        }
        let outcome = await SealedAgent(claude: claude, directory: directory).run(
            request.text, model: model,
            limits: .init(timeout: Self.limit, priority: .userInitiated), refused: refused)
        switch outcome {
        case .stopped: return .stopped
        case .unknownVersion:
            return await failed(
                "Couldn\u{2019}t check the \(Self.program) version.", .outside,
                "Bifrost couldn't check the \(Self.program) version.")
        case .tooOld(let version):
            let minimum = ClaudeVersionCheck.mentionsMinimum
            let update = "Update \(Self.program) to \(minimum) or later to use Explain."
            return await failed(
                update, .outside, "This Mac has \(Self.program) \(version).", next: update)
        case .refusedBefore: return .failed(Self.unsafeText)
        case .notSealed(let version, let what):
            await log.record(
                LogRecord(
                    Self.explaining, .warning, fault: .outside,
                    "Explain is off until you update \(Self.program).",
                    why: "It didn't run with everything turned off.",
                    next: "Update \(Self.program).",
                    said: "Version \(version) \(what)."))
            return .notSealed(version)
        case .ended(let result, let reply): return await answer(result, reply)
        }
    }

    private func answer(
        _ result: ExecResult, _ reply: SealedOutput.Reply?
    ) async -> ExplainOutcome {
        if result.end == .cancelled { return .stopped }
        if result.end == .timedOut {
            return await failed("The agent took too long.", .agent, "The agent took too long.")
        }
        if let reply, reply.isError {
            let why = firstLine(reply.text ?? "")
            if !why.isEmpty {
                return await failed(
                    "The agent said: \(why)", .agent, "The agent ended with an error.", said: why)
            }
        }
        guard result.succeeded, let reply, !reply.isError else {
            let why = firstLine(result.stderr)
            return await failed(
                "The agent couldn\u{2019}t explain this.", .agent, "The agent ended with an error.",
                said: why)
        }
        let answer = cleanText(reply.text ?? "", lines: true).trimmed()
        guard !answer.isEmpty else {
            return await failed("The agent gave no answer.", .agent, "The agent gave no answer.")
        }
        await log.worked(Self.explaining)
        return .answer(answer)
    }

    // words are for the card, and the rest is for the Event log.
    private func failed(
        _ words: String, _ fault: LogFault, _ why: String, next: String? = nil,
        detail: String? = nil, said: String? = nil
    ) async -> ExplainOutcome {
        await log.record(
            LogRecord(
                Self.explaining, fault: fault, "Bifrost couldn't get an explanation.", why: why,
                next: next, detail: detail, said: said))
        return .failed(words)
    }

    // Masked before the cut, so a cut never leaves a part of a token.
    private func firstLine(_ text: String) -> String {
        let line =
            TokenMask.mask(text, secrets: []).split(whereSeparator: \.isNewline).lazy
            .map { cleanText($0.trimmed()) }.first { !$0.isEmpty } ?? ""
        return line.count > Self.detailLength ? "\(line.prefix(Self.detailLength))…" : line
    }

    private func empty() async throws(FileError) {
        let path = directory
        try await BlockingExecutor.run { () throws(FileError) in
            var info = stat()
            if lstat(path, &info) == 0 {
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch {
                    throw FileError(error, call: .remove, path: path)
                }
            }
            do {
                try FileManager.default.createDirectory(
                    atPath: path, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            } catch {
                throw FileError(error, call: .createFolder, path: path)
            }
        }
    }
}
