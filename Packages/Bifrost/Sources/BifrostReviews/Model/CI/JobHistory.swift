// What GitHub knows of a failed job beyond the one failure, for a CI round (docs/behaviour/
// reviews.md, "CI"): where it last passed, on how many commits in a row it has failed, and how it
// does on the target branch. It only helps the agent choose. Nothing here acts on it.
import BifrostFoundation

package struct JobHistory: Sendable, Equatable {
    package enum End: String, Sendable { case passed, failed }

    // The newest commit of the pull request before its head on which the job passed.
    package var passedAt: CommitID?
    // On how many commits in a row it has failed, up to the head.
    package var failedCommits: Int?
    // How it ended on the newest commit of the target. nil also when it still runs there.
    package var onTarget: End?

    package init(passedAt: CommitID? = nil, failedCommits: Int? = nil, onTarget: End? = nil) {
        self.passedAt = passedAt
        self.failedCommits = failedCommits
        self.onTarget = onTarget
    }

    // The commits of the pull request are oldest first, as GitHub gives them. When they don't end
    // at the head, somebody has pushed, and they say nothing about it.
    init(
        of job: HeadCheck, in commits: [CommitChecks], target: CommitChecks?, head: CommitID
    ) {
        onTarget = target.flatMap { Self.end(of: job, on: $0) }
        guard commits.last?.commit == head else { return }
        passedAt = commits.dropLast().last { Self.end(of: job, on: $0) == .passed }?.commit
        let own = commits.map {
            CommitChecks(commit: $0.commit, checks: Self.runs(of: job, on: $0), isWhole: $0.isWhole)
        }
        let count = CITip.failures(of: [job.name], in: own, head: head)
        failedCommits = count > 0 ? count : nil
    }

    // Another workflow can have a job of the same name. When GitHub didn't say which workflow one
    // is from, it can be the same job.
    private static func runs(of job: HeadCheck, on commit: CommitChecks) -> [HeadCheck] {
        commit.checks.filter {
            $0.name == job.name
                && ($0.workflow == job.workflow || $0.workflow == nil || job.workflow == nil)
        }
    }

    // A job that was skipped passed nothing. One that ran more than once on the commit only ended
    // one way when each run did, and for a pass Bifrost has to know them all.
    private static func end(of job: HeadCheck, on commit: CommitChecks) -> End? {
        let runs = runs(of: job, on: commit)
        guard !runs.isEmpty else { return nil }
        if HeadChecks(checks: runs).failedJobs.count == runs.count { return .failed }
        let passed = runs.allSatisfy { $0.outcome == .passed && $0.passedAs == nil }
        return passed && commit.isWhole ? .passed : nil
    }
}
