// Sends your draft (docs/behaviour/reviews.md, "A submission"): the one way a submission goes to
// GitHub, and only from a click. The list and its rules are in SubmissionList and SubmissionChecks,
// and this reads, asks them, saves and writes, one thing at a time from the top.
// - It takes the PR's turn first (PRTurns), so no round, Apply, merge or update changes anything
//   between its last read and its write. A second click while it runs does nothing.
// - Before each write it reads GitHub again. One that has been tried is looked for first, and one
//   that's there already doesn't go. "Not known" holds the write, whatever it's about.
// - Each write is on disk as sent before it goes. What GitHub answers settles it, and when there's
//   no answer only a read does (check). Nothing goes by itself, not even the rest of a list.
// - When it stops before anything went, the list goes and the draft is as it was. Otherwise what's
//   left stays a list, for another click.
// - A push of fixes goes the way an Apply's does, with all that stands before one (FixWork). While
//   it isn't surely on the branch nothing after it goes, and it's only looked for there.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

// What a submission is doing now.
package enum SubmissionStep: Sendable, Equatable {
    // Something else of Bifrost's is still writing to the PR.
    case waiting
    case checking
    // The operation with this ID goes now.
    case sending(String)
}

// Why a submission isn't going on.
package enum SubmissionStop: Sendable, Equatable {
    // Sending is off in this Bifrost.
    case switchedOff
    // There's a fix in it, and pushing one is off.
    case fixesOff
    // A review or an approval from the list of pull requests is going out.
    case busy
    // There's a list already, with something left in it.
    case alreadyOpen
    case shut(SavedReview.Shut)
    // The record isn't on disk, so nothing went.
    case notSaved
    case readFailed(GitHubError)
    case held(SubmissionHold)
    // Something about the fixes stops their push (FixWork.refusal), so nothing went.
    case fixes(String)
    // GitHub's words.
    case refused(String)
    // One that was tried before may be there with other words.
    case mayBeThere
    // One that was tried before, and GitHub's answer doesn't say whether it's there.
    case cannotTell
    case notConfirmed
    // It was in doubt, and it surely isn't there.
    case notThere
    // It's in your pending review.
    case hidden
    case differs
    case unreadable
}

// The target as Git has it: the merge bases with its newest commit, and whether the tip from before
// is still in its history. nil: nobody asked, or Git couldn't tell.
package struct TargetNow: Sendable, Equatable {
    package var bases: FullBases
    package var isOnTop: Bool?

    package init(bases: FullBases, isOnTop: Bool?) {
        self.bases = bases
        self.isOnTop = isOnTop
    }
}

@MainActor
@Observable
package final class Submitter {
    // What you've been shown of the conversations since you wrote, so it doesn't hold a reply.
    private struct Shown {
        var comments: [NodeID: Date] = [:]
        var resolved: Set<NodeID> = []
        // The writes with something like it on GitHub (Submission.Operation.key).
        var alike: Set<String> = []
    }

    package private(set) var steps: [PRKey: SubmissionStep] = [:]
    private var stops: [PRKey: SubmissionStop] = [:]
    // The conversation a stop is about, as GitHub had it then.
    package private(set) var conversations: [PRKey: PRThread] = [:]
    @ObservationIgnored private var shown: [PRKey: Shown] = [:]
    @ObservationIgnored private var emptyReads: [PRKey: EmptyReads] = [:]
    // The click that waits for its turn on each PR. Without it the click has been taken back.
    @ObservationIgnored private var waits: [PRKey: UUID] = [:]

    // The rounds, once they run. Without them no fix goes.
    @ObservationIgnored package weak var fixes: (any FixWork)?

    @ObservationIgnored private let sends: Bool
    @ObservationIgnored private let sendsFixes: Bool
    @ObservationIgnored private let files: ReviewFiles
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let writes: ReviewWrites
    @ObservationIgnored private let turns: PRTurns
    @ObservationIgnored private let target: @MainActor (PRNow, CommitID?) async -> TargetNow?
    @ObservationIgnored private let pause: @MainActor () async -> Void
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let now: () -> Date

    // sends: false leaves every write out, and sendsFixes: false every list whose fixes haven't
    // been pushed yet. target asks Git about the PR's target, with the tip it had before. pause is
    // the wait between two writes, ended asks for a poll, and log is the Event log.
    package init(
        sends: Bool, sendsFixes: Bool, files: ReviewFiles, github: GitHubClient,
        writes: ReviewWrites, turns: PRTurns,
        target: @escaping @MainActor (PRNow, CommitID?) async -> TargetNow? = { _, _ in nil },
        pause: @escaping @MainActor () async -> Void,
        ended: @escaping @MainActor () -> Void = {},
        log: LogWriter = .none,
        now: @escaping () -> Date = Date.init
    ) {
        self.sends = sends
        self.sendsFixes = sendsFixes
        self.files = files
        self.github = github
        self.writes = writes
        self.turns = turns
        self.target = target
        self.pause = pause
        self.ended = ended
        self.log = log
        self.now = now
    }

    // Why the submission of the PR stands still, or nil. After a restart the list itself says so.
    package func stop(_ pr: PRKey) -> SubmissionStop? {
        if steps[pr] != nil { return nil }
        return stops[pr] ?? files[pr].submission.flatMap(Self.stop)
    }

    // The draft's fixes as one commit on the head, for the list. It sends nothing.
    package func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem> {
        await self.fixes?.putTogether(fixes, on: head, of: pr) ?? .failure(.notNow(.notReady))
    }

    // MARK: - The clicks

    // Submit the list. shown: the comments that were on the screen, each with its changedAt.
    package func submit(
        _ list: Submission, for pr: PRKey, shown: [NodeID: Date] = [:],
        look: ComparisonShown? = nil, click: UserClick
    ) async {
        await run(pr, list, shown: shown, look: look, click: click)
    }

    // Send what's left of the list. look: the comparison on the screen, which an approval in it
    // needs again.
    package func postRemaining(
        _ pr: PRKey, shown: [NodeID: Date] = [:], look: ComparisonShown? = nil, click: UserClick
    ) async {
        await run(pr, nil, shown: shown, look: look, click: click)
    }

    // Take back a click that still waits for its turn. Nothing of it has gone or been saved.
    package func stopWaiting(_ pr: PRKey) {
        guard steps[pr] == .waiting else { return }
        waits[pr] = nil
        steps[pr] = nil
    }

    // You've seen what stopped it, a conversation with something new in it or a comment that looks
    // like the one that was tried, and want to send yours all the same. Submit or Post remaining
    // then goes past it.
    package func keep(_ pr: PRKey) {
        guard steps[pr] == nil, let thread = conversations[pr] else { return }
        for comment in thread.comments {
            shown[pr, default: Shown()].comments[comment.id] = comment.changedAt
        }
        if thread.isResolved { shown[pr, default: Shown()].resolved.insert(thread.id) }
        clear(pr)
    }

    // The stop has been seen.
    package func clear(_ pr: PRKey) {
        stops[pr] = nil
        conversations[pr] = nil
    }

    // Take one, or everything that hasn't gone, out of the list. The draft still has it.
    package func takeOut(_ pr: PRKey, _ id: String) { change(pr) { $0.takeOut(id) } }
    package func putBack(_ pr: PRKey) { change(pr) { $0.putBack() } }

    // You looked at what GitHub has in the place of the operation: it's the one you sent, or it
    // isn't. Neither sends anything.
    package func isThere(_ pr: PRKey, _ id: String, click: UserClick) {
        let list = files[pr].submission
        guard change(pr, { $0.isThere(id) }), let list,
            let review = list.operations.first(where: { $0.id == id })?.review
        else { return }
        reviewed(pr, list, review, at: nil)
    }

    package func isNotThere(_ pr: PRKey, _ id: String, click: UserClick) {
        guard change(pr, { $0.isNotThere(id) }), let list = files[pr].submission else { return }
        // You've seen the one that's like it, so the next try needn't ask again.
        if let key = list.operations.first(where: { $0.id == id })?.key(in: list) {
            shown[pr, default: Shown()].alike.insert(key)
        }
    }

    @discardableResult
    private func change(_ pr: PRKey, _ change: (inout SavedReview) -> Bool) -> Bool {
        guard steps[pr] == nil else { return false }
        var isChanged = false
        files.type(pr) { isChanged = change(&$0) }
        if isChanged { clear(pr) }
        return isChanged
    }

    // MARK: - Check again

    // Look for the one that's in doubt. It only reads.
    package func check(_ pr: PRKey) async {
        guard steps[pr] == nil, let list = files[pr].submission, let operation = list.inDoubt
        else { return }
        steps[pr] = .checking
        await look(for: operation, of: list, pr)
        if case .notSent? = files[pr].submission?.next {
            stops[pr] = .notThere
            await unlock(pr)
        } else {
            stops[pr] = nil
        }
        steps[pr] = nil
    }

    // The same for each PR with one in doubt. For after each good poll, so Refresh does it too. A
    // quit right after a push can have left the cards of its fixes, so they go now.
    package func checkAll() async {
        for pr in files.prs {
            guard let list = files[pr].submission else { continue }
            if list.inDoubt != nil { await check(pr) }
            if steps[pr] == nil, let push = list.operations.first, push.state == .confirmed {
                await landed(push, pr)
            }
        }
    }

    private func landed(_ operation: Submission.Operation, _ pr: PRKey) async {
        if let push = operation.push { await fixes?.landed(push, on: pr) }
    }

    // MARK: - The run

    private func run(
        _ pr: PRKey, _ list: Submission?, shown new: [NodeID: Date], look: ComparisonShown?,
        click: UserClick
    ) async {
        guard steps[pr] == nil else { return }
        clear(pr)
        shown[pr, default: Shown()].comments.merge(new) { max($0, $1) }
        steps[pr] = turns.isTaken(pr) ? .waiting : .checking
        let id = UUID()
        waits[pr] = id
        await turns.take(pr)
        guard waits[pr] == id else { return turns.give(pr) }
        waits[pr] = nil
        steps[pr] = .checking
        writes.mayBeReviewed(pr)
        var hasWritten = false
        var stop = await start(pr, list, look)
        if stop == nil { stop = await send(pr, look: look, click: click, &hasWritten) }
        if stop != nil { await unlock(pr) }
        stops[pr] = stop
        turns.give(pr)
        steps[pr] = nil
        // The next poll shows what GitHub has now.
        if hasWritten { ended() }
    }

    // Put the new list on disk, or say why there's nothing to send.
    private func start(
        _ pr: PRKey, _ list: Submission?, _ look: ComparisonShown?
    ) async -> SubmissionStop? {
        guard sends else { return .switchedOff }
        if let shut = files.shut(pr) { return .shut(shut) }
        if writes.running.contains(pr) { return .busy }
        // Nothing has to be read to know that nobody chose this one.
        if look == nil, (list ?? files[pr].submission)?.waitsForApproval == true {
            return .held(.notLooked)
        }
        // The answers in it say that it's fixed, so without the push none of it goes.
        if !sendsFixes, (list ?? files[pr].submission)?.waitsForPush == true { return .fixesOff }
        guard let list else { return nil }
        var isStarted = false
        let isSaved = await files.save(pr) { isStarted = $0.start(list) }
        if !isStarted { return files[pr].submission == nil ? .notSaved : .alreadyOpen }
        return isSaved ? nil : .notSaved
    }

    // With nothing of the list on GitHub, the draft opens again, and the list goes.
    private func unlock(_ pr: PRKey) async {
        guard let list = files[pr].submission, case .notSent = list.next,
            list.operations.allSatisfy({ $0.state == .notSent })
        else { return }
        _ = await files.save(pr) { _ = $0.putBack() }
    }

    // Send from the top until something isn't confirmed. nil: it's all there.
    private func send(
        _ pr: PRKey, look: ComparisonShown?, click: UserClick, _ hasWritten: inout Bool
    ) async -> SubmissionStop? {
        var scope = Submission.CheckScope.everything
        while let list = files[pr].submission {
            guard case .notSent(let next) = list.next else { return Self.stop(list) }
            steps[pr] = .checking
            if hasWritten { await pause() }
            let (reading, found): (SubmissionReading, Found)
            do throws(GitHubError) {
                (reading, found) = try await self.read(list, scope, pr, look: look?.bases)
            } catch {
                log.record(.notRead(pr, error))
                return .readFailed(error)
            }
            log.worked(.reading(pr))

            // An earlier try can have got there after all, and somebody else can have resolved it.
            if next.before != nil || next.isAnyones {
                switch sight(of: next, in: list, found) {
                case .there(let id):
                    guard await settle(pr, next, .there(id), of: list, at: found.time(of: id))
                    else { return .notSaved }
                    continue
                case .hidden(let id):
                    guard await settle(pr, next, .hidden(id), of: list) else { return .notSaved }
                    continue
                case .notKnown: return .cannotTell
                case .changed:
                    guard let key = next.key(in: list) else { return .cannotTell }
                    // Once you've seen it, the next click sends yours.
                    if shown[pr, default: Shown()].alike.insert(key).inserted {
                        conversations[pr] = found.thread(next.conversation)?.thread
                        return .mayBeThere
                    }
                case .missing: break
                }
            }
            if let hold = list.hold(reading, of: pr, scope, look: look?.bases) {
                if case .conversation(let id, _) = hold {
                    conversations[pr] = found.thread(id)?.thread
                }
                return .held(hold)
            }
            // Only the people you said yes to who still need asking. The list on disk loses the
            // others first, so it's right about who was asked, and then GitHub is read again.
            if case .request(let people)? = next.content, let requested = found.requested {
                let still = people.filter {
                    requested.contains($0.id) || found.canBeAsked.contains($0.id)
                }
                if still.isEmpty { return .held(.nobodyToAsk) }
                if still.count < people.count {
                    var isLess = false
                    let isSaved = await files.save(pr) { isLess = $0.asksOnly(still, next.id) }
                    guard isLess, isSaved else { return .notSaved }
                    continue
                }
            }
            let write = next.write(
                on: list.commit, of: reading.fresh.id, asked: found.requested ?? [], click: click)
            if let push = next.push {
                // The last look before it, as what it finds can change any second. A conversation
                // that only gets a reply isn't left out, and neither is one somebody resolved.
                let resolves = list.operations.filter(\.isResolve).compactMap(\.conversation)
                let why = await fixes?.refusal(
                    of: push, on: pr,
                    checked: Set(resolves.filter { reading.conversations[$0] == .open }),
                    shown: shown[pr]?.comments ?? [:])
                if fixes == nil { return .fixes(ProposalTexts.notNow(.notReady)) }
                if let why { return .fixes(why) }
            } else if write == nil {
                return .unreadable
            }

            var goes = false
            // All of the conversation and not only yours, as old comments can be edited later.
            let before: [String]? =
                switch next.content {
                case .reply: found.thread(next.conversation)?.now.comments.map(\.id)
                case .review: reading.fresh.ownReviews
                case .push, .resolve, .request, nil: []
                }
            guard let before else { return .cannotTell }
            let time = now()
            let isSaved = await files.save(pr) {
                goes = $0.willSend(next.id, before: before, at: time)
            }
            guard goes else { return .unreadable }
            guard isSaved else {
                files.type(pr) { _ = $0.settle(next.id, .missing) }
                return .notSaved
            }
            steps[pr] = .sending(next.id)
            hasWritten = true
            scope = .next
            let stop: SubmissionStop? =
                if let write {
                    await go(write, next, list, pr)
                } else if let push = next.push {
                    await go(push, next, list, pr)
                } else { .unreadable }
            if let stop { return stop }
        }
        return .unreadable
    }

    // The write itself, which GitHub can have from here on, and what its answer says.
    private func go(
        _ write: GitHubWrite, _ operation: Submission.Operation, _ list: Submission, _ pr: PRKey
    ) async -> SubmissionStop? {
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch  where !error.writeMayHaveHappened {
            log.record(.notSent(.on(pr, Self.sending), "a part of your review", pr, error))
            _ = await settle(pr, operation, .refused(error.message), of: list)
            return .refused(error.message)
        } catch {
            log.record(.notSent(.on(pr, Self.sending), "a part of your review", pr, error))
            await look(for: operation, of: list, pr)
            return nil
        }
        guard let outcome = operation.outcome(write.answerNode(answer)) else {
            await look(for: operation, of: list, pr)
            return nil
        }
        // A save that fails leaves it as sent on the disk, so a restart looks for it, and the next
        // write isn't saved either.
        _ = await settle(pr, operation, outcome, of: list, at: write.submittedAt(answer))
        // GitHub can put a comment on another line than the one it was sent for.
        if case .there = outcome { log.worked(.on(pr, Self.sending)) }
        guard case .there(let id?) = outcome, let sent = operation.review else { return nil }
        let own = try? await DraftQueries.ownReviews(pr, viewer: list.account, on: github)
        if own?.first(where: { $0.id == id })?.matches(sent, on: list.commit) == false {
            _ = await settle(pr, operation, .differs(id), of: list)
        }
        return nil
    }

    // The push itself. Unless it's clear that it didn't get there, only a look at the branch goes
    // on from here.
    private func go(
        _ push: SentPush, _ operation: Submission.Operation, _ list: Submission, _ pr: PRKey
    ) async -> SubmissionStop? {
        do throws(PushRefusal) {
            guard let fixes else { throw .unknown("") }
            let made = try await fixes.push(push, on: pr, sends: true)
            _ = await settle(pr, operation, .there(made.hex), of: list)
            log.worked(.on(pr, Self.pushing))
            return nil
        } catch {
            let isUnknown = if case .unknown = error { true } else { false }
            log.record(
                LogRecord(
                    .on(pr, Self.pushing), fault: .outside,
                    isUnknown
                        ? "Bifrost can't tell whether your changes to \(pr.text) were pushed."
                        : "Bifrost couldn't push your changes to \(pr.text).",
                    why: error.detail.flatMap { StepReason.words($0) },
                    next: isUnknown
                        ? "Look at the branch on GitHub before you try again." : nil,
                    detail: error.detail))
            if isUnknown {
                await look(for: operation, of: list, pr)
                return nil
            }
            let words = error.inSubmission
            _ = await settle(pr, operation, .refused(words), of: list)
            return .refused(words)
        }
    }

    // What the branch says of a push that may have gone. A branch that's somewhere else doesn't
    // have it, and one that couldn't be read says nothing.
    private func sight(of push: SentPush, _ pr: PRKey) async -> SubmissionSight {
        guard let fixes else { return .notKnown }
        do throws(PushRefusal) {
            return .there(try await fixes.push(push, on: pr, sends: false).hex)
        } catch {
            return switch error {
            case .unknown(""), .moved, .rewritten, .deleted: .missing
            default: .notKnown
            }
        }
    }

    // Look for the operation that's in doubt, and settle it if the read says enough.
    private func look(
        for operation: Submission.Operation, of list: Submission, _ pr: PRKey
    ) async {
        let time = now()
        // By now it's saved as sent, and what was there before with it.
        guard let saved = files[pr].submission?.operations.first(where: { $0.id == operation.id }),
            let found = try? await find([saved], list, pr)
        else { return }
        let sight = sight(of: saved, in: list, found)
        let outcome = emptyReads[pr, default: EmptyReads()].outcome(
            of: sight, for: saved, at: time)
        guard let outcome else { return }
        var at: Date?
        if case .there(let id) = outcome { at = found.time(of: id) }
        _ = await settle(pr, saved, outcome, of: list, at: at)
    }

    // Save what became of the operation. at: GitHub's time for a review.
    private func settle(
        _ pr: PRKey, _ operation: Submission.Operation, _ outcome: SubmissionOutcome,
        of list: Submission, at: Date? = nil
    ) async -> Bool {
        var settled = files[pr]
        guard settled.settle(operation.id, outcome, at: at) else { return false }
        // The same answer as before needs no write.
        if settled == files[pr] { return true }
        let isSaved = await files.save(pr) { _ = $0.settle(operation.id, outcome, at: at) }
        guard case .there = outcome else { return isSaved }
        switch operation.content {
        case .review(let review): reviewed(pr, list, review, at: at)
        // The saved one has the commit GitHub made.
        case .push: if let push = files[pr].submission?.operations.first { await landed(push, pr) }
        case .request(let people): await fixes?.asked(people, for: list.commit, on: pr)
        case .reply, .resolve, nil: break
        }
        return isSaved
    }

    private func reviewed(_ pr: PRKey, _ list: Submission, _ review: SentReview, at: Date?) {
        let verdict: ReviewVerdict =
            switch review.verdict {
            case .approve: .approve
            case .comment: .comment
            case .requestChanges: .requestChanges
            }
        writes.reviewedFromDraft(
            pr, ConfirmedReview(verdict, head: list.commit.hex, at: at), on: list.commit)
    }

    // Where a list that isn't going stands.
    private static func stop(_ list: Submission) -> SubmissionStop? {
        switch list.next {
        case .done, .notSent: nil
        case .inDoubt(let operation): operation.state == .hidden ? .hidden : .notConfirmed
        case .differs: .differs
        case .unreadable: .unreadable
        }
    }

    private static let sending = "Sending the review"
    private static let pushing = "Pushing your changes"

    // MARK: - The reads

    // What GitHub has where the writes go.
    private struct Found {
        // nil for a conversation that's gone.
        var threads: [NodeID: ConversationRead?] = [:]
        // nil when nothing asked for them.
        var own: [OwnReview]?
        // Everybody GitHub lists as asked for a review, and whoever of the list has been asked for
        // this commit already. nil when nothing asked, or not all came.
        var requested: Set<NodeID>?
        // Whose latest decision still lets them be asked.
        var canBeAsked: Set<NodeID> = []
        var push: SubmissionSight?

        func thread(_ id: NodeID?) -> ConversationRead? { id.flatMap { threads[$0] ?? nil } }
        func time(of review: String?) -> Date? {
            own?.first { $0.id == review }?.submittedAt
        }
    }

    // Everything the checks of the scope ask about, read now.
    private func read(
        _ list: Submission, _ scope: Submission.CheckScope, _ pr: PRKey, look: FullBases?
    ) async throws(GitHubError) -> (SubmissionReading, Found) {
        let left = list.operations.filter { $0.state != .confirmed }
        let checked = scope == .next ? Array(left.prefix(1)) : left
        let found = try await find(checked, list, pr)
        let review = checked.lazy.compactMap(\.review).first
        let isApproval = review?.verdict == .approve
        let tip = review == nil ? nil : try await SubmissionQueries.tip(pr, on: github)
        // It has the head, the checks and the state, which can change any second.
        func readFresh() async throws(GitHubError) -> FreshPR {
            try await DraftQueries.fresh(
                pr, viewer: list.account, approval: isApproval, on: github)
        }
        let fresh = try await readFresh()
        var standings: [NodeID: ConversationStanding] = [:]
        for id in found.threads.keys {
            standings[id] = standing(of: id, found.thread(id)?.thread, in: list, pr)
        }
        var reading = SubmissionReading(
            fresh: fresh, tip: tip, reviews: found.own?.filter { !$0.isReply }.map(\.id),
            conversations: standings)
        let hasOldLines = review?.comments.contains { $0.side == .left } ?? false
        if let tip, hasOldLines || isApproval && tip != look?.tip {
            let now = PRNow(key: pr, head: list.commit, target: fresh.target, tip: tip)
            let target = await target(now, look?.tip)
            reading.bases = target?.bases
            reading.isOnTop = target?.isOnTop
            // Git can take minutes over that, and nothing old may stand under an approval. The tip
            // in here says whether the target is still the one Git looked at.
            reading.fresh = try await readFresh()
        }
        return (reading, found)
    }

    private func find(
        _ operations: [Submission.Operation], _ list: Submission, _ pr: PRKey
    ) async throws(GitHubError) -> Found {
        var found = Found()
        for id in operations.compactMap(\.conversation) where found.threads[id] == nil {
            found.threads[id] = .some(try await SubmissionQueries.conversation(id, on: github))
        }
        if operations.contains(where: { $0.review != nil }) {
            found.own = try await DraftQueries.ownReviews(pr, viewer: list.account, on: github)
        }
        for case .request(let people)? in operations.map(\.content) {
            // Somebody a round asked can have answered since, and then GitHub doesn't list them.
            let asked = fixes?.askedAlready(for: list.commit, on: pr) ?? []
            let now = try await SubmissionQueries.asked(pr, on: github)
            found.requested = now?.requested
                .union(people.filter { asked.contains($0.login) }.map(\.id))
            found.canBeAsked = now?.canBeAsked ?? []
        }
        // One that's never been tried is nowhere.
        if let tried = operations.first(where: { $0.before != nil }), let push = tried.push {
            found.push = await sight(of: push, pr)
        }
        return found
    }

    private func sight(
        of operation: Submission.Operation, in list: Submission, _ found: Found
    ) -> SubmissionSight {
        if operation.review != nil {
            return .review(
                operation, on: list.commit, in: found.own, limit: DraftQueries.ownReviewsLimit)
        }
        if operation.push != nil { return found.push ?? .notKnown }
        if case .request(let people)? = operation.content {
            return .request(people, in: found.requested)
        }
        guard let id = operation.conversation, let read = found.threads[id] else {
            return .notKnown
        }
        // In a conversation that's gone there's nothing to find, and nothing to post either.
        guard let read else { return .missing }
        return operation.isResolve
            ? .resolve(read.now) : .reply(operation, by: list.account, in: read.now)
    }

    // A reply and its resolve share what you'd last seen when you wrote the first of them.
    private func standing(
        of id: NodeID, _ thread: PRThread?, in list: Submission, _ pr: PRKey
    ) -> ConversationStanding {
        guard let thread else { return .gone }
        let writes = list.operations.filter { $0.conversation == id }
        guard let lastSeen = writes.compactMap(\.lastSeen).min() else { return .notKnown }
        let reply = writes.first { !$0.isResolve && $0.state == .confirmed }?.githubID
        return ConversationStanding(
            thread, lastSeen: lastSeen, reply: reply.flatMap(NodeID.init),
            shown: shown[pr]?.comments ?? [:],
            isResolvedShown: shown[pr]?.resolved.contains(id) ?? false)
    }
}

extension Submission {
    // The one only a read goes on from. One that GitHub surely has isn't.
    fileprivate var inDoubt: Operation? {
        switch next {
        case .inDoubt(let operation): operation
        case .differs(let operation): operation.githubID == nil ? operation : nil
        case .done, .notSent, .unreadable: nil
        }
    }
}

extension Submission.Operation {
    fileprivate var isResolve: Bool { if case .resolve? = content { true } else { false } }

    // The conversation it goes into, and what you'd last seen there.
    fileprivate var conversation: NodeID? {
        switch content {
        case .reply(let reply): reply.conversation
        case .resolve(let tick): tick.conversation
        case .push, .review, .request, nil: nil
        }
    }
    fileprivate var lastSeen: Date? {
        switch content {
        case .reply(let reply): reply.lastSeen
        case .resolve(let tick): tick.lastSeen
        case .push, .review, .request, nil: nil
        }
    }

    // nil for a push, which Git does. asked: the people who don't need asking again.
    fileprivate func write(
        on commit: CommitID, of pr: NodeID, asked: Set<NodeID>, click: UserClick
    ) -> GitHubWrite? {
        switch content {
        case .reply(let reply): .replyToThread(thread: reply.conversation, body: reply.text)
        case .resolve(let tick): .resolveThread(tick.conversation)
        case .review(let review):
            .reviewCommit(
                pr: pr, commit: commit, event: review.verdict, body: review.body,
                threads: review.comments, click: click)
        case .request(let people):
            .requestReviews(pr: pr, users: people.map(\.id).filter { !asked.contains($0) })
        case .push, nil: nil
        }
    }

    // What GitHub's answer says of it, or nil when that isn't clear.
    fileprivate func outcome(_ answer: [String: JSONValue]?) -> SubmissionOutcome? {
        guard let answer else { return nil }
        if isResolve { return answer["isResolved"] == .bool(true) ? .there(nil) : nil }
        guard let id = answer["id"]?.string else { return nil }
        // That's the pull request's.
        if case .request? = content { return .there(nil) }
        return answer["state"]?.string == "PENDING" ? .hidden(id) : .there(id)
    }
}
