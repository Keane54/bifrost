// The commits you reviewed, each kept in the clone under a ref of its own (SeenRef), so "since your
// review" still has something to compare with after a force-push. Each fetch writes over the one
// ref of the PR, and git may then clear the old head away. The merge bases of the review are
// ancestors of its commit, so the same ref keeps them, also when the target was rewritten.
// - The ref is made once GitHub has the review (sent), so nothing waits for it, and a click that
//   was refused, cancelled or cut off leaves none. Without one the comparison shows everything.
// - git writes a ref to a lock file and renames it, and refuses a commit that isn't there, so a
//   full disk, a crash or a second Bifrost leaves the whole ref or none.
// - A newer review takes the older refs of the PR along (sent), and each start drops those of PRs
//   with nothing saved any more (tidy). Removing the clones takes them all.
// - A ref only keeps a commit around. Whether you reviewed it is for GitHub's review to say.
import BifrostFoundation
import Foundation
import OSLog

@MainActor
package final class SeenCommits {
    private static let logger = Logger(bifrost: "reviews")

    private let git: RepoGit
    // One at a time and in order, so tidying up after one review never takes the ref of the next.
    private let work = SerialWork()

    package init(git: RepoGit) { self.git = git }

    // GitHub has a review of the commit: keep it, in the place of the older ones.
    package func sent(_ commit: CommitID, _ pr: PRKey) {
        work.add { [git] in
            let ref = SeenRef(number: pr.number, commit: commit)
            let kept = await git.run(.keepSeen(ref), in: .clone(pr.repo))
            guard kept.succeeded else { return Self.failed("keep a reviewed commit", kept) }
            await Self.drop(pr.repo, number: pr.number, git) { $0.commit != commit }
        }
    }

    // Reviews starts: drop the refs of each PR that has nothing saved. mayHold says whether
    // something may be.
    package func tidy(mayHold: @escaping @MainActor @Sendable (PRKey) -> Bool) {
        work.add { [git] in
            for repo in await Self.clones(git.layout) {
                await Self.drop(repo, number: nil, git) { ref in
                    PRKey(repo: repo, number: ref.number).map(mayHold) == false
                }
            }
        }
    }

    // Wait until the work so far has ended. A test uses it.
    package func idle() async { await work.idle() }

    // MARK: - The steps

    private static func drop(
        _ repo: RepoName, number: Int?, _ git: RepoGit, where old: (SeenRef) -> Bool
    ) async {
        let listed = await git.run(.seenRefs(number: number), in: .clone(repo))
        guard listed.succeeded else { return failed("list the reviewed commits", listed) }
        for line in listed.stdout.split(separator: "\n") {
            guard let ref = line.split(separator: " ").last.flatMap({ SeenRef(name: $0) }), old(ref)
            else { continue }
            let dropped = await git.run(.dropSeen(ref), in: .clone(repo))
            if !dropped.succeeded { failed("drop a reviewed commit", dropped) }
        }
    }

    // The repositories with a clone: repos/<owner>/<name>. One that's still being made has a name
    // no repository can have.
    @concurrent nonisolated private static func clones(
        _ layout: ReviewsLayout
    ) async -> [RepoName] {
        func names(_ folder: URL) -> [String] {
            let path = folder.path(percentEncoded: false)
            return (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        }
        return names(layout.reposRoot).sorted().flatMap { owner in
            names(layout.reposRoot.appending(path: owner)).sorted().compactMap {
                RepoName(owner: owner, name: $0)
            }
        }
    }

    private static func failed(_ what: String, _ result: ExecResult) {
        logger.error(
            """
            Bifrost couldn't \(what, privacy: .public). \
            \(RepoStore.reason(result), privacy: .private)
            """)
    }
}
