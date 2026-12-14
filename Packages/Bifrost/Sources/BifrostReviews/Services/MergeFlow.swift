// The Merge button's write (docs/behaviour/reviews.md, "Merging"). The panel asks the user first
// and checks that the row still offers the same merge (ReviewsPanelModel.merge), and this flow
// reads the PR fresh and sends the one write through the closed GitHubWrite, with the click of
// the user.
// - Nothing goes while Bifrost works on the PR (busy: a round, a queued round or its job, an
//   Apply, an own request, or writes that wait in an outbox), also when that work starts during
//   the read.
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
//   that went leaves a line in the Event log.
import BifrostFoundation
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
    // The PRs whose merge runs now.
    @ObservationIgnored private var running: Set<PRKey> = []
    // The polls that had started when each merge that GitHub took, or may have taken, ended. The
    // PR waits until a later poll answers.
    private var held: [PRKey: Int] = [:]

    // polls gives the polls of the watcher, busy whether Bifrost works on a PR now
    // (ReviewRounds.isBusy), ended asks for a poll, and eventLine adds a line to the Event log.
    package init(
        github: GitHubClient, polls: @escaping @MainActor () -> PollCount = { PollCount() },
        busy: @escaping @MainActor (PRKey) -> Bool = { _ in false },
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.github = github
        self.polls = polls
        self.busy = busy
        self.ended = ended
        self.eventLine = eventLine
    }

    // True while a merge of the PR that GitHub took, or may have taken, waits for a poll that
    // started after it.
    package func waitsForPoll(_ pr: PRKey) -> Bool {
        guard let started = held[pr] else { return false }
        return polls().answered <= started
    }

    // Merge the head of the offer that the user confirmed with the method. An answer that doesn't
    // say the PR merged is a bad answer.
    package func merge(
        _ pr: PRKey, _ offer: MergeOffer, method: MergeMethod, click: UserClick
    ) async throws(MergeRefusal) {
        guard !running.contains(pr), !waitsForPoll(pr), !busy(pr), offer.methods.contains(method)
        else { throw .notReady }
        running.insert(pr)
        defer { running.remove(pr) }
        let fresh: FreshMerge
        do throws(GitHubError) {
            fresh = try await MergeQueries.fresh(pr, on: github)
        } catch {
            throw .failed(error)
        }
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
            throw .failed(error)
        }
        hold(pr)
        ended()
        guard write.answerNode(answer)?["merged"] == .bool(true) else {
            throw .failed(.badAnswer)
        }
        eventLine(MergeTexts.mergedEvent(pr, base: offer.base))
    }

    // The PR waits for a poll that starts after now. A wait that a poll ended goes.
    private func hold(_ pr: PRKey) {
        let count = polls()
        held = held.filter { count.answered <= $0.value }
        held[pr] = count.started
    }
}
