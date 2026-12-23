import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// One module job: the CLI runs once in the module's own folder under the job root, with JobArgs'
// pinned arguments, the masked text on stdin, the run and stdout caps, SIGKILL, utility priority
// and a process group of its own. The folder is emptied before and after, so nothing a job leaves
// behind outlives it or reaches the next one. The module only ever gets a fixed refusal, as stderr
// can hold anything, and the detail goes to the Event log masked and cut to detailLength units.
package struct JobRun: Sendable {
    static let detailLength = 200

    private let claude: ClaudeRunner
    private let root: URL
    private let limits: CallLimits
    private let log: @Sendable (String) -> Void
    private let records: LogWriter

    package init(
        claude: ClaudeRunner, root: URL, limits: CallLimits, records: LogWriter = .none,
        log: @escaping @Sendable (String) -> Void
    ) {
        self.claude = claude
        self.root = root
        self.limits = limits
        self.log = log
        self.records = records
    }

    // A cancel ends the run with SIGKILL to the CLI's whole process group, and the answer waits
    // until the CLI has gone, so a module whose last panel closed never leaves one behind.
    // started hears the CLI's pid once it runs, which the Performance panel lists.
    @concurrent package func run(
        _ request: JobRequest, module: String, model: ModelChoice, secrets: [String],
        started: @escaping @Sendable (pid_t) -> Void = { _ in }
    ) async -> Result<WireValue, CallRefusal> {
        guard Self.isFolderName(module) else { return .failure(.jobFailed) }
        let folder = root.appending(path: module, directoryHint: .notDirectory)
        do throws(FileError) {
            try await empty(folder)
        } catch {
            await fail(error.message, of: module, .bifrost, secrets: secrets)
            return .failure(.jobFailed)
        }
        // The module's text is somebody else's, and an older CLI ignores the switch that keeps an
        // @path in it from being read, so the job doesn't start on one, or on one whose version
        // can't be read.
        let version = await ClaudeVersion.check(
            claude, minimum: ClaudeVersionCheck.mentionsMinimum,
            directory: folder.path(percentEncoded: false))
        guard !Task.isCancelled else { return .failure(.jobCancelled) }
        guard version.ok else {
            await records.record(
                LogRecord(
                    .job(of: module), fault: .outside, "A module job didn't start.",
                    why: JobArgs.tooOld(version.version)))
            return .failure(.jobFailed)
        }
        // An administrator's managed hooks and plugins still run under safe mode and can start
        // programs of their own, so the CLI leads its own process group, and every kill goes to
        // the whole group, with one more once the CLI has ended unless a kill already reached
        // it. A child that leaves the group with setsid or setpgid can still outlive the job, and
        // so can anything a hook starts through launchd, with open, launchctl or an XPC service,
        // as that was never in the group.
        let result = await claude.run(
            JobArgs.arguments(model: model), directory: folder.path(percentEncoded: false),
            timeout: limits.jobRun, killSignal: .kill, waitsForEnd: true,
            outputLimit: limits.jobOutputBytes,
            input: Data(JobArgs.text(request, secrets: secrets).utf8), priority: .utility,
            extraEnvironment: SealedRun.environment, ownsGroup: true, started: started)
        // The answer still counts if the folder won't empty now, and the next job empties it
        // again before it starts.
        do throws(FileError) {
            try await empty(folder)
        } catch {
            log(error.message)
        }
        switch result.end {
        case .cancelled:
            return .failure(.jobCancelled)
        case .timedOut:
            return .failure(.jobTimedOut)
        case .exited(0):
            let answer = JobArgs.answer(
                stdout: result.stdout, json: request.json, secrets: secrets)
            if answer == .failure(.jobFailed) {
                await fail(Self.detail(of: result), of: module, .agent, secrets: secrets)
            } else {
                await records.worked(.job(of: module))
            }
            return answer
        case .notStarted where result.stderr == Command.groupRefusedText:
            await records.record(
                LogRecord(
                    .job(of: module), fault: .outside, "A module job didn't start.",
                    why: JobArgs.groupRefused))
            return .failure(.jobFailed)
        default:
            await fail(Self.detail(of: result), of: module, .agent, secrets: secrets)
            return .failure(.jobFailed)
        }
    }

    // Makes the root private, then takes the module's folder away whatever it holds and makes it
    // again with mode 0700. A link in the folder's place goes as a link, so the empty never
    // reaches anything outside the root.
    private func empty(_ folder: URL) async throws(FileError) {
        let root = root
        try await BlockingExecutor.run { () throws(FileError) in
            try ModuleStoreFiles.makePrivate(root)
            let path = folder.path(percentEncoded: false)
            var info = stat()
            if lstat(path, &info) == 0 {
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch {
                    throw FileError(error, call: .remove, path: path)
                }
            } else if errno != ENOENT {
                throw .system(.check, path: path, code: errno)
            }
            try ModuleStoreFiles.makePrivate(folder)
        }
    }

    // A module's id is already a safe name, but this is where it becomes a path, so anything that
    // could step out of the root is turned down here as well.
    private static func isFolderName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
            && !name.utf8.contains(0)
    }

    // What went wrong, for the log: an error result's text, else stderr, else how the run ended.
    private static func detail(of result: ExecResult) -> String {
        if let text = JobArgs.errorText(stdout: result.stdout), !text.trimmed().isEmpty {
            return text
        }
        if !result.stderr.trimmed().isEmpty { return result.stderr }
        if result.end == .exited(0) { return "the job's answer couldn't be read." }
        return ErrorText.ended("the job", result.end)
    }

    // The Event log gets the detail's first line, in memory only, as it can be the agent's. It's
    // masked before it's cut, so a cut can never leave part of a token showing.
    private func fail(
        _ detail: String, of module: String, _ fault: LogFault, secrets: [String]
    ) async {
        let masked = SecretFilter.filter(detail, secrets: secrets)
        let line =
            masked.split(whereSeparator: \.isNewline).lazy.map { cleanText($0.trimmed()) }
            .first { !$0.isEmpty } ?? ""
        let cut = FieldText.cut(line[...], to: Self.detailLength)
        await records.record(
            LogRecord(.job(of: module), fault: fault, "A module job failed.", said: String(cut)))
    }
}
