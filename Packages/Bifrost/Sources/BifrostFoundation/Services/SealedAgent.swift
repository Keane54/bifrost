import Foundation

// The one place that starts a sealed run (SealedRun). Explain, the writer of the Daily update and
// the module jobs all go through here, so none of them can send its text to a CLI that's too old to
// keep files out of it, or use an answer of a run that started with something it shouldn't have.
package struct SealedAgent: Sendable {
    // What differs from one caller to the next.
    package struct Limits: Sendable {
        package var timeout: Duration
        package var outputBytes: Int
        package var priority: QualityOfService
        // Turns an event of the output down before anything decodes it.
        package var reads: @Sendable (Data) -> Bool

        package init(
            timeout: Duration, outputBytes: Int = 1_048_576, priority: QualityOfService,
            reads: @escaping @Sendable (Data) -> Bool = { _ in true }
        ) {
            self.timeout = timeout
            self.outputBytes = outputBytes
            self.priority = priority
            self.reads = reads
        }
    }

    package enum Outcome: Sendable {
        // Nothing was sent: a cancel came first, the version couldn't be read or is too old, or
        // it's the one that wasn't sealed before.
        case stopped
        case unknownVersion
        case tooOld(ClaudeCodeVersion)
        case refusedBefore(ClaudeCodeVersion)
        // The run had something it shouldn't have, or didn't say, so its answer is gone. what is
        // for the Event log.
        case notSealed(ClaudeCodeVersion, what: String)
        // The run is over, well or not. A cancel and the time limit are in the result.
        case ended(ExecResult, SealedOutput.Reply?)
    }

    private let claude: ClaudeRunner
    private let directory: String

    // directory is the caller's own folder, made ready by it.
    package init(claude: ClaudeRunner, directory: String) {
        self.claude = claude
        self.directory = directory
    }

    // refused is the version that wasn't sealed before. A cancel kills the CLI and everything in
    // its process group, and this comes back once it has gone. started hears its pid.
    @concurrent package func run(
        _ text: String, model: ModelChoice, limits: Limits, refused: String? = nil,
        started: (@Sendable (pid_t) -> Void)? = nil
    ) async -> Outcome {
        // An older CLI reads each file that an @path in the text names.
        let check = await ClaudeVersion.check(
            claude, minimum: ClaudeVersionCheck.mentionsMinimum, directory: directory)
        if Task.isCancelled { return .stopped }
        guard let version = check.version else { return .unknownVersion }
        guard check.ok else { return .tooOld(version) }
        if version.description == refused { return .refusedBefore(version) }
        let result = await claude.run(
            SealedRun.arguments(model: model), directory: directory, timeout: limits.timeout,
            killSignal: .kill, waitsForEnd: true, outputLimit: limits.outputBytes,
            input: Data(text.utf8), priority: limits.priority,
            extraEnvironment: SealedRun.environment, ownsGroup: true, started: started)
        let output = SealedOutput(result.stdout, reads: limits.reads)
        if !output.found.isEmpty {
            return .notSealed(
                version, what: "started with \(output.found.joined(separator: "; "))")
        }
        // A run that failed before it began, with no network for example, says nothing about how
        // it would have started, so only one that ended well has to.
        if !output.hasStart && result.succeeded {
            return .notSealed(version, what: "didn't say what it started with")
        }
        return .ended(result, output.reply)
    }
}
