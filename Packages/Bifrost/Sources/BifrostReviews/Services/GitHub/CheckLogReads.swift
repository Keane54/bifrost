// Reads why a job of GitHub Actions failed, for the window (docs/behaviour/review-window.md,
// "Checks") and for a CI round (CILogs), so both say the same: the job, then the log of the step
// that failed, which is much smaller than the log of the whole job. It only reads, and it keeps
// nothing on disk.
import BifrostFoundation
import Foundation

extension OpenPRReader {
    package func log(_ pr: PRKey, job id: JobID) async throws(GitHubError) -> CheckLog {
        let reader = CheckLogReader(github: github, repos: repos)
        let job = try await reader.job(pr, id)
        guard !job.steps.isEmpty else { return CheckLog(job: job, body: .none) }
        return try await reader.log(pr, id, of: job, step: job.failedStep)
    }
}

@MainActor
struct CheckLogReader {
    let github: GitHubClient
    let repos: RepoStore

    func job(_ pr: PRKey, _ id: JobID) async throws(GitHubError) -> JobRead {
        guard let job = JobRead.decode(try await github.fetch(.job(pr.repo, id))) else {
            throw .badAnswer
        }
        return job
    }

    // The log of the step, or of the whole job with none.
    func log(
        _ pr: PRKey, _ id: JobID, of job: JobRead, step: JobRead.Step?
    ) async throws(GitHubError) -> CheckLog {
        let log: Data
        do throws(GitHubError) {
            log = try await github.fetch(
                step.map { .stepLog(pr.repo, id, step: $0.number) } ?? .jobLog(pr.repo, id))
        } catch where error.isGone {
            return CheckLog(job: job, step: step?.name, body: .gone)
        }
        let files = await logFiles(pr, job.head)
        return CheckLog(
            job: job, step: step?.name, body: .text(await Self.logText(log, files ?? LogFiles([]))),
            knewFiles: files != nil)
    }

    // A large log takes seconds, so that's off the main actor.
    @concurrent private static func logText(_ log: Data, _ files: LogFiles) async -> LogText {
        LogText.read(log, files: files)
    }

    // nil: the clone isn't here, or doesn't have the commit yet.
    private func logFiles(_ pr: PRKey, _ head: CommitID?) async -> LogFiles? {
        guard let head, await repos.clones.hasClone(pr.repo) else { return nil }
        let clone = CloneReader(git: repos.git, repo: pr.repo)
        return (try? await clone.paths(in: head)).map { LogFiles($0) }
    }
}

extension CloneReader {
    // Every file of the repository in the commit.
    @concurrent func paths(in commit: CommitID) async throws -> [String] {
        try await mustRun(.treeEntries(commit, [])).stdout.nulFields.compactMap { entry in
            let sides = entry.split(separator: "\t", maxSplits: 1)
            return sides.count == 2 ? String(sides[1]) : nil
        }
    }
}
