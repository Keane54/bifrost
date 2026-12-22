// The commits you reviewed, each kept in the clone under a ref of its own (SeenRef), so "since your
// review" still has something to compare with after a force-push. Each fetch writes over the one
// ref of the PR, and git may then clear the old head away. The merge bases of the review are
// ancestors of its commit, so the same ref keeps them, also when the target was rewritten.
// - The ref is made just before a review goes (keep). git gets only RepoGit.seenTimeout for it, and
//   the review goes without it too: the comparison then shows everything.
// - git writes a ref to a lock file and renames it, and refuses a commit that isn't there, so a
//   full disk, a crash or a second Bifrost leaves the whole ref or none.
// - Once a newer review went, the refs of the older ones go (sent), and all of them go with what's
//   saved of the PR (gone). Removing the clones takes them along.
import BifrostFoundation
import OSLog

@MainActor
package final class SeenCommits {
    private static let logger = Logger(bifrost: "reviews")

    private let git: RepoGit
    // One at a time and in order, so tidying up after one review never takes the ref of the next.
    private let work = SerialWork()

    package init(git: RepoGit) { self.git = git }

    // Keep the commit. False when git couldn't, which stops nothing.
    @discardableResult
    package func keep(_ commit: CommitID, _ pr: PRKey) async -> Bool {
        await work.run { [git] in
            let ref = SeenRef(number: pr.number, commit: commit)
            let made = await git.run(.keepSeen(ref), in: .clone(pr.repo))
            if !made.succeeded { Self.failed("keep a reviewed commit", pr, made) }
            return made.succeeded
        }
    }

    // A review of the commit went, so it takes the place of the older ones.
    package func sent(_ commit: CommitID, _ pr: PRKey) { drop(pr) { $0 != commit } }

    // What's saved of the PR went.
    package func gone(_ pr: PRKey) { drop(pr) { _ in true } }

    // Wait for what was asked so far.
    package func idle() async { await work.idle() }

    // Each ref goes only while it still points at the commit it's named after.
    private func drop(_ pr: PRKey, where old: @escaping @Sendable (CommitID) -> Bool) {
        work.add { [git] in
            let listed = await git.run(.seenRefs(number: pr.number), in: .clone(pr.repo))
            guard listed.succeeded else {
                return Self.failed("list the reviewed commits", pr, listed)
            }
            let prefix = SeenRef.prefix(pr.number)
            for line in listed.stdout.split(separator: "\n") {
                guard let name = line.split(separator: " ").last, name.hasPrefix(prefix),
                    let commit = CommitID(String(name.dropFirst(prefix.count))), old(commit)
                else { continue }
                let ref = SeenRef(number: pr.number, commit: commit)
                let dropped = await git.run(.dropSeen(ref), in: .clone(pr.repo))
                if !dropped.succeeded { Self.failed("drop a reviewed commit", pr, dropped) }
            }
        }
    }

    private static func failed(_ what: String, _ pr: PRKey, _ result: ExecResult) {
        logger.error(
            """
            Bifrost couldn't \(what, privacy: .public) of \(pr.text, privacy: .private). \
            \(RepoStore.reason(result), privacy: .private)
            """)
    }
}
