import BifrostFoundation
import Foundation

// The one lock over everything Bifrost keeps for modules: what the user allowed each of them
// (Modules/heimdall.json and the stamps in module-grants), the two lists of modules, the installed
// copies and each module's storage. A copy of Bifrost saves those whole from its own memory, so two
// copies running modules on one support folder could give back a permission the user took away in
// the other, on a healthy disk and with nothing to show for it. So one copy at a time runs modules.
//
// The app takes the lock before it opens any store (Shell.Start), and keeps it until its process
// ends, so it outlives the last save of a quit, and a crash frees it too. A copy that doesn't get
// it gives way to the one that has it. When it can't find that one it starts as a build with no
// module host does, and opens none of the files.
package enum ModulesLock {
    // A copy that's quitting still holds the lock while it saves, for 2 s at most (QuitWait), and
    // so does a child it had just forked, until that child's exec. So a held lock is tried again
    // for 4 s before it counts as another copy's, and a start that finds it free never waits.
    static let pause = Duration.milliseconds(100)
    static let tries = 40

    static func file(in support: URL) -> URL {
        support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: ".lock", directoryHint: .notDirectory)
    }

    // Takes the lock off the main actor. Only a held lock is tried again, as anything else that
    // stops a lock, such as a folder that can't be written, won't put itself right in 4 s.
    @concurrent package static func take(
        in support: URL, clock: any Clock<Duration> = ContinuousClock()
    ) async throws(FileLock.Failure) -> FileLock {
        let file = file(in: support)
        var left = tries
        while true {
            do throws(FileLock.Failure) {
                return try await BlockingExecutor.run { () throws(FileLock.Failure) -> FileLock in
                    try FileLock.take(file)
                }
            } catch {
                guard error == .held, left > 0 else { throw error }
                left -= 1
                try? await clock.sleep(for: pause)
            }
        }
    }
}
