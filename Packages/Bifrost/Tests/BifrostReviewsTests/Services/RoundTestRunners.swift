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

// The runner of git of the round tests that writes a file right before a git add after arm: the
// edit of a person in the seconds between the last check and the fix commit. In a round that
// commits a fix, the check on what goes out adds the files once before the fix's own add.
final class EditBeforeAddRunner: CommandRunner {
    private let real = ProcessRunner()
    private let edit = Mutex<(file: String, text: String, adds: Int)?>(nil)
    private let failsReset = Mutex(false)
    private let committed = Mutex(false)

    // adds: which add from now on the edit comes before.
    func arm(file: String, text: String, before adds: Int = 1) {
        edit.withLock { $0 = (file, text, adds) }
    }

    // From now on git fails each reset that moves the index back once the fix's commit exists (the
    // move of that commit back to changes). The check on what goes out resets before it.
    // fromNow: the fix's commit is there already, from before a quit.
    func failMixedReset(fromNow: Bool = false) {
        failsReset.withLock { $0 = true }
        if fromNow { committed.withLock { $0 = true } }
    }

    func run(_ command: Command) async -> ExecResult {
        if command.arguments.contains("commit") { committed.withLock { $0 = true } }
        if command.arguments.contains("--mixed"), failsReset.withLock({ $0 }),
            committed.withLock({ $0 })
        {
            return ExecResult(.exited(1), stderr: "fatal: the reset failed")
        }
        let job = edit.withLock { edit -> (file: String, text: String, adds: Int)? in
            guard command.arguments.contains("add"), let next = edit else { return nil }
            edit = next.adds > 1 ? (next.file, next.text, next.adds - 1) : nil
            return next.adds > 1 ? nil : next
        }
        if let job {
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

// The runner of git of the round tests whose patches are too long to read after arm, as git's
// output has a limit. The lists of names stay short, so they still work.
final class LongDiffRunner: CommandRunner {
    private let real = ProcessRunner()
    private let armed = Mutex(false)

    func arm() { armed.withLock { $0 = true } }

    func run(_ command: Command) async -> ExecResult {
        let isPatch = command.arguments.contains { $0 == "--src-prefix=a/" || $0 == "--cc" }
        if isPatch, armed.withLock({ $0 }) {
            return ExecResult(.overflow, stderr: "The output is over the limit.")
        }
        return await real.run(command)
    }
}
