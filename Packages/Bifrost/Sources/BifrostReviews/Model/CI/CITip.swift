// Whether Checks says that Bifrost could look at failing CI for you (docs/behaviour/
// review-window.md, "Checks"). It only ever leads to the setting, and turns nothing on. The setting
// is off then, so no round has kept anything about earlier commits, and GitHub is asked.
import BifrostFoundation
import Foundation

// What ran on one commit of the pull request.
package struct CommitChecks: Sendable, Equatable {
    package var commit: CommitID
    package var checks: [HeadCheck]
    // Bifrost could read all of it.
    package var isWhole: Bool

    package init(commit: CommitID, checks: [HeadCheck], isWhole: Bool = true) {
        self.commit = commit
        self.checks = checks
        self.isWhole = isWhole
    }
}

package enum CITip {
    // One failure is normal, and so is a fix that doesn't work the first time. At the third you've
    // tried twice.
    package static let enough = 3

    // The settings leave room for it: it's off, and the repository isn't ignored.
    package static func isOffered(_ repo: RepoName, _ config: ReviewsConfig) -> Bool {
        !config.fixCI && !IgnoreRule.matches(config.ignore, repo)
    }

    // The failed jobs it's about, or none when a round couldn't start for this pull request even
    // with the setting on (CIRule.startsRound), or when it isn't yours. A job that doesn't have to
    // pass counts only when no check has to. One that GitHub doesn't say it of never does.
    package static func jobs(_ head: HeadRead, account: String?) -> Set<String> {
        guard let account, PullRequestWire.same(head.author, account), head.state == .open,
            !head.isFork, head.mergeable != .conflicting,
            case .failing(let failed) = head.checks.verdict
        else { return [] }
        let hasRequired = head.checks.checks.contains { $0.need != .notRequired }
        return Set(failed.filter { $0.need == .required || !hasRequired }.map(\.name))
    }

    // On how many commits in a row one of the jobs has failed, up to the head. The commits are
    // oldest first. One without the job was pushed together with a later one, so it's passed over.
    // Anything else than a failure ends it, and so does what Bifrost can't read.
    package static func failures(
        of jobs: Set<String>, in commits: [CommitChecks], head: CommitID
    ) -> Int {
        guard commits.last?.commit == head else { return 0 }
        return jobs.map { job in
            var count = 0
            for commit in commits.reversed() {
                let runs = commit.checks.filter { $0.name == job }
                if runs.isEmpty, commit.isWhole { continue }
                guard !runs.contains(where: { $0.outcome == .running }),
                    !HeadChecks(checks: runs).failedJobs.isEmpty
                else { break }
                count += 1
            }
            return count
        }.max() ?? 0
    }
}
