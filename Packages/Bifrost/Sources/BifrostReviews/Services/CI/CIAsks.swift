// The click on Fix with Huginn (docs/behaviour/reviews.md, "CI"): a fresh read, and then one CI
// round in the queue for the commit that was on the screen.
import BifrostFoundation
import Foundation

extension ReviewRounds {
    // Why no round can start for the checks of this read, or nil.
    package func ciAskOff(_ pr: PRKey, _ read: HeadRead) -> CIAskOff? {
        CIAskRule.off(
            pr, read, state: store.state, config: config, busy: removing || conflictBusy(pr))
    }

    // Queue the round. The result is why it didn't, or nil. The rule is asked again in the save
    // itself, so a second click, or a poll that was first, never makes it two.
    package func askForCIFix(_ pr: PRKey, head: CommitID) async -> CIAskOff? {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await HeadQueries.read(pr, client: github)
        } catch {
            return .failed(error)
        }
        guard read.head == head, CIAskRule.isOffered(read, account: answer()?.viewer) else {
            return .changed
        }
        let (time, config, busy) = (now(), config, removing || conflictBusy(pr))
        var off: CIAskOff?
        await store.update { state in
            off = CIAskRule.off(pr, read, state: state, config: config, busy: busy)
            guard off == nil else { return }
            var prState = state.prs[pr] ?? PRState()
            var mark = CIRule.chainMark(prState.ci, head: head)
            mark.ask(on: head)
            prState.ci = mark
            state.prs[pr] = prState
            state.queue.append(QueueEntry(pr: pr, kind: .ci, at: time))
        }
        if let off { return off }
        quietCI[pr] = nil
        changed()
        // The click gives one start on a clone that needs trust.
        setup.allowOneStart(pr.repo)
        queue.add(QueuedJob(pr: pr, kind: .ci, since: time, rank: .asked))
        return nil
    }
}
