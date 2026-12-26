import BifrostFoundation
import Foundation
import Synchronization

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

// The wall time of the rounds: a test moves it with CIWorld.pass.
@MainActor
final class WallTime {
    var date = Rows.now
}
