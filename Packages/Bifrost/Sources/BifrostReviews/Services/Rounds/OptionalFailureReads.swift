// Reads the failed checks that a merge doesn't need, for the input of a review (docs/behaviour/
// reviews.md, "Review rounds"). Nothing that goes wrong here stops the review.
import BifrostFoundation

extension OpenPRReader {
    // read: how the pull request is on GitHub, or nil when that couldn't be read. nil: Bifrost
    // can't tell how the checks of the commit are.
    func optionalFailures(_ pr: PRKey, in read: HeadRead?, on head: CommitID) async
        -> [OptionalFailure]?
    {
        guard let read, let checks = OptionalFailure.checks(in: read, on: head) else { return nil }
        var failures: [OptionalFailure] = []
        for check in checks {
            var log: CheckLog?
            if let job = check.job { log = try? await self.log(pr, job: job) }
            failures.append(OptionalFailure(name: check.name(among: read.checks.checks), log))
        }
        return failures
    }
}
