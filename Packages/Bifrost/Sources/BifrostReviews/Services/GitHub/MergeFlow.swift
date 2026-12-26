// The Merge button's write (docs/behaviour/reviews.md, "Merging"). The sheet of the review
// window asks the user first and checks that the row still offers the same merge (MergeModel), and
// this flow reads the PR fresh and sends the one write through the closed GitHubWrite, with the
// click of the user.
// - Nothing goes while Bifrost works on the PR (busy: a round, a queued round or its job, an
//   Apply, an own request, or writes that wait in an outbox; and PRTurns: a submission), also
//   when that work starts during the read. Nor while an update of its branch goes or may still
//   land (BranchFlow.isBusy).
// - Just before the write, Bifrost reads the PR again (MergeQueries.fresh), as Approve does, and
//   sends only when GitHub still says it's open, not a draft and CLEAN, on the head and base the
//   sheet named, with the method allowed and no merge queue on the base (MergeRule.refusal). The
//   poll can be minutes old.
// - The write merges the head the row showed (expectedHeadOid) and leaves the commit message to
//   GitHub's default, apart from what the user changed of it in the sheet of the review window. It
//   never deletes the branch.
// - One merge of a PR runs at a time. After a merge that GitHub took, or may have taken, the PR
//   waits for the answer of a poll that started after it (waitsForPoll), so a second confirm
//   can't send a second merge before the row goes.
// - Bifrost polls after every write, so a merged PR leaves the list and a refused one shows what
//   GitHub says now. A write that GitHub may have made is never sent again by itself. A merge
//   that went leaves a line in the Event log, as does one that was held back after the read, and a
//   read or a write that failed a record. One in doubt is looked for after each good poll, until
//   it's there or half a minute has passed without it (check).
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
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let turns: PRTurns
    @ObservationIgnored private let now: () -> Date
    // Each merge in doubt: the branch it would have gone into, and when it was sent.
    private struct Doubt: Equatable {
        var base: String
        var at: Date
    }
    @ObservationIgnored private var inDoubt: [PRKey: Doubt] = [:]
    // The PRs whose merge runs now.
    package private(set) var running: Set<PRKey> = []
    // Update branch (BranchFlow sets it). A merge and an update of one PR never go together.
    @ObservationIgnored package weak var updates: BranchFlow?
    // The polls that had started when each merge that GitHub took, or may have taken, ended. The
    // PR waits until a later poll answers.
    private var held: [PRKey: Int] = [:]
    // What became of the last merge of each PR that got as far as GitHub, for the review window,
    // whose sheet can be closed by then.
    package private(set) var results: [PRKey: MergeResult] = [:]

    // polls gives the polls of the watcher, busy whether Bifrost works on a PR now
    // (ReviewRounds.isBusy), ended asks for a poll, and eventLine and log write to the Event log.
    package init(
        github: GitHubClient, polls: @escaping @MainActor () -> PollCount = { PollCount() },
        busy: @escaping @MainActor (PRKey) -> Bool = { _ in false },
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }, log: LogWriter = .none,
        turns: PRTurns = PRTurns(), now: @escaping () -> Date = Date.init
    ) {
        self.turns = turns
        self.now = now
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
        _ pr: PRKey, _ offer: MergeOffer, method: MergeMethod,
        message: MergeMessage = MergeMessage(), click: UserClick
    ) async throws(MergeRefusal) {
        if updates?.isBusy(pr) == true { throw .updating }
        guard !isBusy(pr), !busy(pr), !turns.isTaken(pr),
            offer.methods.contains(method)
        else { throw .notReady }
        await turns.take(pr)
        defer { turns.give(pr) }
        running.insert(pr)
        defer { running.remove(pr) }
        results[pr] = nil
        let fresh: FreshMerge
        do throws(GitHubError) {
            fresh = try await MergeQueries.fresh(pr, on: github)
        } catch {
            log.record(.notRead(pr, error))
            results[pr] = .failed(error, head: offer.head)
            throw .failed(error)
        }
        log.worked(.reading(pr))
        inDoubt[pr] = nil
        // Work of Bifrost's own can start during the read.
        if busy(pr) { throw refused(pr, offer, .notReady) }
        if let refusal = MergeRule.refusal(fresh, confirmed: offer, method: method) {
            throw refused(pr, offer, refusal)
        }
        guard
            let write = MergeRule.write(
                fresh, confirmed: offer, method: method, message: message, click: click)
        else { throw refused(pr, offer, .notReady) }
        let sent = now()
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch {
            if error.writeMayHaveHappened { hold(pr) }
            ended()
            throw failed(pr, offer, error, sent: sent)
        }
        hold(pr)
        ended()
        guard write.answerNode(answer)?["merged"] == .bool(true) else {
            throw failed(pr, offer, .badAnswer, sent: sent)
        }
        merged(pr, base: offer.base, line: MergeTexts.mergedEvent(pr, base: offer.base))
    }

    // The sheet can be closed by now, so it's kept for Overview.
    private func refused(
        _ pr: PRKey, _ offer: MergeOffer, _ refusal: MergeRefusal
    ) -> MergeRefusal {
        results[pr] = .refused(refusal, head: offer.head)
        eventLine(MergeTexts.refusedEvent(pr, refusal))
        return refusal
    }

    private func failed(
        _ pr: PRKey, _ offer: MergeOffer, _ error: GitHubError, sent: Date
    ) -> MergeRefusal {
        log.record(.notSent(.on(pr, Self.merging), "the merge", pr, error))
        if error.writeMayHaveHappened { inDoubt[pr] = Doubt(base: offer.base, at: sent) }
        results[pr] =
            error.writeMayHaveHappened ? .notConfirmed : .failed(error, head: offer.head)
        return .failed(error)
    }

    private func merged(_ pr: PRKey, base: String, line: String) {
        inDoubt[pr] = nil
        results[pr] = .merged(base: base)
        log.worked(.on(pr, Self.merging))
        eventLine(line)
    }

    // Look for each merge in doubt. For after each good poll. GitHub can still be at it, so one
    // that isn't there yet only counts as that after half a minute, as with an update. Somebody
    // else can have merged it meanwhile, also into another branch, so GitHub says where it went.
    package func check() async {
        for (pr, doubt) in inDoubt where !isBusy(pr) {
            guard let fresh = try? await MergeQueries.fresh(pr, on: github), !isBusy(pr),
                inDoubt[pr] == doubt
            else { continue }
            if fresh.state == .merged {
                merged(
                    pr, base: fresh.base, line: MergeTexts.foundMergedEvent(pr, base: fresh.base))
            } else if now().timeIntervalSince(doubt.at) >= Submission.settleTime {
                inDoubt[pr] = nil
                results[pr] = .notThere
            }
        }
    }

    // MARK: - The sheet of the review window

    // The PR as GitHub has it now, and what it would say in the commit of each method. Neither
    // decides the write, which reads for itself.
    package func facts(_ pr: PRKey) async throws(GitHubError) -> MergeFacts {
        try await MergeQueries.facts(pr, on: github)
    }

    package func messages(
        _ pr: PRKey, _ methods: [MergeMethod]
    ) async throws(GitHubError) -> [MergeMethod: MergeMessage] {
        try await MergeQueries.messages(pr, methods, on: github)
    }

    // The result has been seen. One that merged stays, as the PR never opens again, and so does one
    // in doubt until a read has said how it went.
    package func clear(_ pr: PRKey) {
        guard !isBusy(pr), inDoubt[pr] == nil, results[pr]?.base == nil else { return }
        results[pr] = nil
    }

    // The PR waits for a poll that starts after now. A wait that a poll ended goes.
    private func hold(_ pr: PRKey) {
        let count = polls()
        held = held.filter { count.answered <= $0.value }
        held[pr] = count.started
    }
}
