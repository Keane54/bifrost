// The Merge button's write (docs/behaviour/reviews.md, "Merging"). The panel asks the user first
// and checks that the row still offers the same merge (ReviewsPanelModel.merge), and this flow
// reads the PR fresh and sends the one write through the closed GitHubWrite, with the click of
// the user.
// - Nothing goes while Bifrost works on the PR (busy: a round, a queued round or its job, an
//   Apply, an own request, or writes that wait in an outbox; and PRTurns: a submission), also
//   when that work starts during the read. Nor while an update of its branch goes or may still
//   land (BranchFlow.isBusy).
// - Just before the write, Bifrost reads the PR again (MergeQueries.fresh), as Approve does, and
//   sends only when GitHub still says it's open, not a draft and CLEAN, on the head and base the
//   dialog named, with the method allowed (MergeRule.write). The poll can be minutes old.
// - The write merges the head the row showed (expectedHeadOid) and leaves the commit message to
//   GitHub's default. It never deletes the branch.
// - One merge of a PR runs at a time. After a merge that GitHub took, or may have taken, the PR
//   waits for the answer of a poll that started after it (waitsForPoll), so a second confirm
//   can't send a second merge before the row goes.
// - Bifrost polls after every write, so a merged PR leaves the list and a refused one shows what
//   GitHub says now. A write that GitHub may have made is never sent again by itself. A merge
//   that went leaves a line in the Event log, and a read or a write that failed a record. For one
//   in doubt the first good poll after it reads the PR once more, only to say so if it did merge
//   (check).
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class MergeFlow {
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let polls: @MainActor () -> PollCount
    @ObservationIgnored private let busy: @MainActor (PRKey) -> Bool
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let turns: PRTurns
    // The branch that each merge in doubt would have gone into.
    @ObservationIgnored private var inDoubt: [PRKey: String] = [:]
    // The PRs whose merge runs now.
    package private(set) var running: Set<PRKey> = []
    // Update branch (BranchFlow sets it). A merge and an update of one PR never go together.
    @ObservationIgnored package weak var updates: BranchFlow?
    // The polls that had started when each merge that GitHub took, or may have taken, ended. The
    // PR waits until a later poll answers.
    private var held: [PRKey: Int] = [:]

    // polls gives the polls of the watcher, busy whether Bifrost works on a PR now
    // (ReviewRounds.isBusy), ended asks for a poll, and eventLine and log write to the Event log.
    package init(
        github: GitHubClient, polls: @escaping @MainActor () -> PollCount = { PollCount() },
        busy: @escaping @MainActor (PRKey) -> Bool = { _ in false },
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }, log: LogWriter = .none,
        turns: PRTurns = PRTurns()
    ) {
        self.turns = turns
        self.github = github
        self.polls = polls
        self.busy = busy
        self.ended = ended
        self.eventLine = eventLine
        self.log = log
    }

    private static let merging = "Merging"

    // True while a merge of the PR that GitHub took, or may have taken, waits for a poll that
    // started after it.
    package func waitsForPoll(_ pr: PRKey) -> Bool {
        guard let started = held[pr] else { return false }
        return polls().answered <= started
    }

    // A merge of the PR runs, or GitHub may still do one.
    package func isBusy(_ pr: PRKey) -> Bool { running.contains(pr) || waitsForPoll(pr) }

    // Merge the head of the offer that the user confirmed with the method. An answer that doesn't
    // say the PR merged is a bad answer.
    package func merge(
        _ pr: PRKey, _ offer: MergeOffer, method: MergeMethod, click: UserClick
    ) async throws(MergeRefusal) {
        if updates?.isBusy(pr) == true { throw .updating }
        guard !isBusy(pr), !busy(pr), !turns.isTaken(pr),
            offer.methods.contains(method)
        else { throw .notReady }
        await turns.take(pr)
        defer { turns.give(pr) }
        running.insert(pr)
        defer { running.remove(pr) }
        let fresh: FreshMerge
        do throws(GitHubError) {
            fresh = try await MergeQueries.fresh(pr, on: github)
        } catch {
            log.record(.notRead(pr, error))
            throw .failed(error)
        }
        log.worked(.reading(pr))
        inDoubt[pr] = nil
        // Work of Bifrost's own can start during the read.
        guard !busy(pr),
            let write = MergeRule.write(fresh, confirmed: offer, method: method, click: click)
        else { throw .notReady }
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch {
            if error.writeMayHaveHappened { hold(pr) }
            ended()
            throw failed(pr, offer, error)
        }
        hold(pr)
        ended()
        guard write.answerNode(answer)?["merged"] == .bool(true) else {
            throw failed(pr, offer, .badAnswer)
        }
        merged(pr, base: offer.base)
    }

    private func failed(_ pr: PRKey, _ offer: MergeOffer, _ error: GitHubError) -> MergeRefusal {
        log.record(.notSent(.on(pr, Self.merging), "the merge", pr, error))
        if error.writeMayHaveHappened { inDoubt[pr] = offer.base }
        return .failed(error)
    }

    private func merged(_ pr: PRKey, base: String) {
        inDoubt[pr] = nil
        log.worked(.on(pr, Self.merging))
        eventLine(MergeTexts.mergedEvent(pr, base: base))
    }

    // Look once at each merge in doubt. For after each good poll.
    package func check() async {
        for (pr, base) in inDoubt where !isBusy(pr) {
            guard let fresh = try? await MergeQueries.fresh(pr, on: github), !isBusy(pr),
                inDoubt[pr] == base
            else { continue }
            inDoubt[pr] = nil
            if fresh.state == .merged { merged(pr, base: base) }
        }
    }

    // The PR waits for a poll that starts after now. A wait that a poll ended goes.
    private func hold(_ pr: PRKey) {
        let count = polls()
        held = held.filter { count.answered <= $0.value }
        held[pr] = count.started
    }
}
