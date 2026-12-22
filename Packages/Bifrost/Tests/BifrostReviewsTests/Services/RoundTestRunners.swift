import BifrostFoundation
import Foundation
import Synchronization

// The runner of git of the round tests that writes a file at the first status command after arm:
// the reset of the worktree (a review round) and the count of the changes (a request round) run
// one, so the file changes after the end of the turn.
final class RewritingRunner: CommandRunner {
    private let real = ProcessRunner()
    private let rewrite = Mutex<(file: String, text: String)?>(nil)

    func arm(file: String, text: String) {
        rewrite.withLock { $0 = (file, text) }
    }

    func run(_ command: Command) async -> ExecResult {
        if command.arguments.contains("status"), let job = rewrite.withLock({ $0.take() }) {
            try? job.text.write(toFile: job.file, atomically: false, encoding: .utf8)
        }
        return await real.run(command)
    }
}

// The runner of git of the round tests that writes a file right before the first git add after
// arm: the edit of a person in the seconds between the last check and the fix commit.
final class EditBeforeAddRunner: CommandRunner {
    private let real = ProcessRunner()
    private let edit = Mutex<(file: String, text: String)?>(nil)
    private let failsReset = Mutex(false)

    func arm(file: String, text: String) {
        edit.withLock { $0 = (file, text) }
    }

    // From now on git fails each reset that moves the index back (the move of a commit back to
    // changes).
    func failMixedReset() {
        failsReset.withLock { $0 = true }
    }

    func run(_ command: Command) async -> ExecResult {
        if command.arguments.contains("--mixed"), failsReset.withLock({ $0 }) {
            return ExecResult(.exited(1), stderr: "fatal: the reset failed")
        }
        if command.arguments.contains("add"), let job = edit.withLock({ $0.take() }) {
            try? job.text.write(toFile: job.file, atomically: false, encoding: .utf8)
        }
        return await real.run(command)
    }
}

// The real git with a step of the test before and after each command, for something that happens
// while Bifrost reads a copy.
final class StepRunner: CommandRunner {
    typealias Step = @Sendable (_ arguments: [String], _ ended: Bool) async -> Void

    private let real = ProcessRunner()
    private let step = Mutex<Step?>(nil)

    func onCommand(_ step: @escaping Step) {
        self.step.withLock { $0 = step }
    }

    func run(_ command: Command) async -> ExecResult {
        await step.withLock { $0 }?(command.arguments, false)
        let result = await real.run(command)
        await step.withLock { $0 }?(command.arguments, true)
        return result
    }
}
