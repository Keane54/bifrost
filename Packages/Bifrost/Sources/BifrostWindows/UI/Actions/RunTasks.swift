// The tasks of the action runner and its starts. A task leaves the list at its end, and stop() at
// the quit cancels the tasks that did not end.
@MainActor
final class RunTasks {
    // The tasks that did not end, by number.
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var count = 0
    #if DEBUG
    // The task of the last run (ActionRunner.lastTask).
    private(set) var last: Task<Void, Never>?
    #endif

    // Start the work of a run. last: the task is the last run that a test waits for. The open of
    // the worktree of a Delete dialog is not: the Delete itself still runs.
    func start(last: Bool = true, _ work: @escaping @MainActor () async -> Void) {
        count += 1
        let number = count
        let task = Task { [weak self] in
            await work()
            self?.tasks[number] = nil
        }
        tasks[number] = task
        #if DEBUG
        if last { self.last = task }
        #endif
    }

    // A command that runs stops through SessionActions.stop.
    func stop() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }
}
