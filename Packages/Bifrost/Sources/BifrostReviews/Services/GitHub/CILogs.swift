// The read of the logs of the failed Actions jobs of a CI round (task C1 of the CI watcher). A
// round gives Claude the logs and what they say went wrong, and Claude decides Fix, Retry or Needs
// you. Bifrost reads the logs of at most maxJobs jobs, one after the other, with the reader of the
// window (CheckLogReader), so the agent starts from the reason that the window shows.
import BifrostFoundation
import Foundation

package enum CILogs {
    // The most jobs whose logs one round reads.
    package static let maxJobs = 5

    // One JobLog for each Actions job, in job ID order, each job one time. A job after the first
    // maxJobs gets "not read" and no read. A cancel stops the reads before the next one, and the
    // result then holds only the jobs that were read. keep: the most bytes of each log.
    @MainActor static func read(
        _ jobs: [HeadCheck], pr: PRKey, reader: CheckLogReader, keep: Int = CILog.keptBytes
    ) async -> [JobLog] {
        var seen: Set<JobID> = []
        let actions = jobs.filter { check in
            guard let job = check.job else { return false }
            return seen.insert(job).inserted
        }.sorted { ($0.job?.value ?? 0) < ($1.job?.value ?? 0) }
        var result: [JobLog] = []
        for (position, check) in actions.enumerated() {
            guard let job = check.job else { continue }
            if Task.isCancelled { break }
            if position >= maxJobs {
                result.append(JobLog(check: check, text: nil, cut: false, missing: "not read"))
                continue
            }
            do {
                result.append(try await log(of: check, job, pr, reader, keep: keep))
            } catch {
                result.append(
                    JobLog(
                        check: check, text: nil, cut: false, missing: reason(error),
                        later: error.passes ? error : nil))
            }
        }
        return result
    }

    // What always runs after the failed step can push it out of the end of the job's own log. That
    // one is for when GitHub doesn't say which step it was, or has no log for just that one. It
    // also goes beside a step's log that doesn't say why, as an earlier step that was allowed to
    // fail can be the reason.
    @MainActor private static func log(
        of check: HeadCheck, _ id: JobID, _ pr: PRKey, _ reader: CheckLogReader, keep: Int
    ) async throws(GitHubError) -> JobLog {
        var job = JobRead()
        do throws(GitHubError) {
            job = try await reader.job(pr, id)
            if let step = job.failedStep,
                let log = try await reader.log(pr, id, of: job, step: step).text
            {
                var whole: LogText?
                if log.reason == nil, log.pointsTo == nil, !Task.isCancelled {
                    whole = try? await reader.log(pr, id, of: job, step: nil).text
                }
                return await entry(check, log, step: step.name, whole: whole, keep: keep)
            }
        } catch where hasNone(error) {}
        guard let log = try await reader.log(pr, id, of: job, step: nil).text else {
            return JobLog(check: check, text: nil, cut: false, missing: gone)
        }
        return await entry(check, log, keep: keep)
    }

    // GitHub answered, so the log of the whole job can still come. After no answer it isn't tried,
    // as each read can take a minute.
    private static func hasNone(_ error: GitHubError) -> Bool {
        switch error {
        case .badAnswer: true
        case .refused: !error.passes
        default: false
        }
    }

    // A large log takes a while to put together, so that's off the main actor.
    @concurrent private static func entry(
        _ check: HeadCheck, _ log: LogText, step: String? = nil, whole: LogText? = nil, keep: Int
    ) async -> JobLog {
        let own = CILog.cut(text(log), keep: keep)
        return JobLog(
            check: check, text: own.text, cut: own.cut, missing: nil, step: step,
            reason: log.reason, pointsTo: log.pointsTo,
            jobText: whole.map { CILog.cut(text($0), keep: keep).text })
    }

    private static func text(_ log: LogText) -> String {
        log.lines.map { $0 + "\n" }.joined()
    }

    private static let gone = "gone"

    private static func reason(_ error: GitHubError) -> String {
        switch error {
        case .badAnswer: "too large"
        case _ where error.isGone: gone
        default: "unreadable"
        }
    }
}
