// The reviews you write on github.com (docs/behaviour/review-diff.md, "Since last review"). GitHub
// says which commit one was about but not what the target was then, so Bifrost has to work that
// out when it first sees the review. It knows the target from the poll before. If the target only
// moved on since, and that changed nothing about where the pull request starts, the merge bases
// are those of the review, and they're saved with it. Otherwise nothing is.
import BifrostFoundation
import Foundation

@MainActor
package final class OutsideReviews {
    private let git: RepoGit
    private let files: ReviewFiles
    private let seen: SeenCommits
    // One at a time, as each review goes by what's saved of the ones before it.
    private let work = SerialWork()
    // The targets of the last few polls, oldest first, and when each came. More than one, as
    // GitHub's search can take a while to list a review.
    private var polls: [(at: Date, targets: [PRKey: PRTarget])] = []
    private static let pollsKept = 3

    package init(git: RepoGit, files: ReviewFiles, seen: SeenCommits) {
        self.git = git
        self.files = files
        self.seen = seen
    }

    // A good poll came.
    package func polled(_ answer: PollAnswer, now: Date) {
        for pr in answer.reviewed + answer.closed {
            // One from before all of them may have had another target, and nobody can say.
            guard let yours = pr.yours,
                let target = polls.last(where: { $0.at < yours.at })?.targets[pr.key],
                target.name == pr.target?.name, let commit = yours.commit.flatMap(CommitID.init),
                isNew(commit, yours.at, pr.key)
            else { continue }
            work.add { [weak self] in await self?.save(commit, yours.at, pr.key, target) }
        }
        var targets: [PRKey: PRTarget] = [:]
        for pr in answer.toReview { targets[pr.key] = pr.target }
        for pr in answer.reviewed { targets[pr.key] = pr.target }
        polls = (polls + [(now, targets)]).suffix(Self.pollsKept)
    }

    // Wait until the work so far has ended. A test uses it.
    package func idle() async { await work.idle() }

    // False for a review that Bifrost sent itself and saved with its base.
    private func isNew(_ commit: CommitID, _ at: Date, _ pr: PRKey) -> Bool {
        guard let last = files[pr].reviewed, last.base != nil else { return true }
        return last.at < at && last.commit != commit
    }

    private func save(_ commit: CommitID, _ at: Date, _ pr: PRKey, _ target: PRTarget) async {
        // With no clone, or no answer from GitHub, it's left out like any other that can't be told.
        let reader = CloneReader(git: git, repo: pr.repo)
        guard let base = try? await reader.base(of: commit, pr, since: target),
            isNew(commit, at, pr)
        else { return }
        seen.sent(commit, pr)
        files.type(pr) { $0.lastReview = ReviewedVersion(commit: commit, base: base, at: at) }
    }
}

extension CloneReader {
    // The base of the reviewed commit at any moment since the target was as it's given here, or
    // nil when it hasn't been the same one all that time.
    @concurrent func base(
        of commit: CommitID, _ pr: PRKey, since target: PRTarget
    ) async throws -> ReviewedBase? {
        // A ref of its own, so it never gets in the way of a round that fetches the PR.
        let ref = "refs/bifrost/target/\(pr.number)"
        _ = try await mustRun(.fetch(refspec: "+refs/heads/\(target.name.text):\(ref)"))
        let read = try await mustRun(.revParse(ref + "^{commit}"))
        guard let tip = CommitID(read.stdout.trimmed()), try await has(commit, pr),
            try await areAll([target.tip], in: tip)
        else { return nil }
        let bases = try await mergeBases(commit, target.tip)
        guard !bases.isEmpty, Set(bases) == Set(try await mergeBases(commit, tip)) else {
            return nil
        }
        return ReviewedBase(branch: target.name.text, mergeBases: bases)
    }
}
