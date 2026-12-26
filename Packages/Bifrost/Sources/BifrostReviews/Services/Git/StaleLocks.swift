// The lock files that a git left in a clone when it was killed, by a power cut say. git takes such
// a file for another git that still works, so it would refuse every fetch or commit there from then
// on. RepoGit clears them before its own first command in each clone. Bifrost's own gits have all
// ended by then (RepoGit.run), and one that you run there yourself holds a lock for a moment, so
// only a lock older than a minute goes.
import BifrostFoundation
import Foundation
import Synchronization

final class StaleLocks: Sendable {
    static let grace = 60.0
    // Each clone gets one look, and every other command there waits for it.
    private let looks = Mutex<[RepoName: Task<Void, Never>]>([:])

    func clear(_ place: GitPlace, _ layout: ReviewsLayout) async {
        let repo: RepoName
        switch place {
        case .newClone: return
        case .clone(let name): repo = name
        case .worktree(let pr), .saved(let pr, _): repo = pr.repo
        }
        let look = looks.withLock { looks in
            if let look = looks[repo] { return look }
            let look = Task {
                await BlockingExecutor.run {
                    Self.clear(GitPlace.gitFolder(repo, layout), before: Date() - Self.grace)
                }
            }
            looks[repo] = look
            return look
        }
        await look.value
    }

    // git locks a ref beside it, and what belongs to a worktree in the worktree's record. Of the
    // object store, which can be big, only the top has any.
    static func clear(_ folder: String, before time: Date) {
        for part in ["", "/objects", "/objects/info"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder + part)) ?? []
            for name in names { clear(lock: folder + part + "/" + name, before: time) }
        }
        for part in ["/refs", "/worktrees"] {
            let names = FileManager.default.enumerator(atPath: folder + part)
            while let name = names?.nextObject() as? String {
                clear(lock: folder + part + "/" + name, before: time)
            }
        }
    }

    // git lets no branch or tag have a name with this end.
    private static func clear(lock path: String, before time: Date) {
        guard path.hasSuffix(".lock") else { return }
        let stamp = PathStamp(path)
        if stamp.isFile, stamp.written < time { unlink(path) }
    }
}
