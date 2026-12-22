import BifrostFoundation
import Foundation

// Remembers that the Setup panel has shown (docs/behaviour/live.md, "When it opens"), as an empty
// file in the support folder.
//
// It's a file of its own because settings.json can't hold this. setupDone is already true for the
// people who only saw the older dialogs, and two copies of Bifrost each write the whole of
// settings.json, so one could undo the note of the other. Only one copy can make this file, and an
// older Bifrost leaves it alone.
package struct SetupSeen: Sendable {
    package static let fileName = "setup-panel-seen"

    package enum Claim: Sendable, Equatable {
        // This call made the file, so the panel has not shown before.
        case first
        // The file was there.
        case seen
        case failed(FileError)
    }

    private let path: String

    package init(folder: URL) {
        path = folder.appending(path: Self.fileName).path(percentEncoded: false)
    }

    // Make the file. It runs off the main actor.
    package func claim() async -> Claim {
        await BlockingExecutor.run { claimNow() }
    }

    private func claimNow() -> Claim {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            let code = errno
            return code == EEXIST ? .seen : .failed(.system(.save, path: path, code: code))
        }
        close(file)
        return .first
    }
}
