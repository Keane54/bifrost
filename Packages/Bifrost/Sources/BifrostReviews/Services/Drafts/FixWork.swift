// The fixes of a submission (docs/behaviour/reviews.md, "A submission"): putting them together into
// one commit, what may stop its push, the push itself, and what's left to do once it's on the
// branch. Submitter decides when, and saves each step in its list. All the checks are the ones an
// Apply has (ApplyChecks), so nothing stands before one and not before the other.
import BifrostFoundation
import Foundation

@MainActor
package protocol FixWork: AnyObject {
    // The fixes as one commit on the head, or the one that doesn't fit. It pushes nothing.
    func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem>

    // Why the push can't go now, in words, or nil. checked: the conversations the submission
    // resolves itself and found open, with nothing new in them. shown: the comments you've been
    // shown, each with its changedAt.
    func refusal(
        of push: SentPush, on pr: PRKey, checked: Set<NodeID>, shown: [NodeID: Date]
    ) async -> String?

    // Push it, and give the commit GitHub has it as. sends: false only looks on the branch.
    func push(
        _ push: SentPush, on pr: PRKey, sends: Bool
    ) async throws(PushRefusal) -> CommitID

    // It's on the branch as that commit, so the cards of its fixes go. Doing it again changes
    // nothing.
    func landed(_ push: SentPush, on pr: PRKey) async

    // These people have been asked to look at the commit, so no round asks them again for it.
    func asked(_ people: [AskedReviewer], for commit: CommitID, on pr: PRKey) async

    // The logins of everybody who's been asked to look at the commit, by a round or a submission.
    func askedAlready(for commit: CommitID, on pr: PRKey) -> Set<String>
}

extension ReviewRounds: FixWork {
    package func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem> {
        if removing { return .failure(.notNow(.notReady)) }
        return await draftFixes.putTogether(fixes, on: head, of: pr)
    }

    package func refusal(
        of push: SentPush, on pr: PRKey, checked: Set<NodeID>, shown: [NodeID: Date]
    ) async -> String? {
        if let reason = applyRefusal(pr, items: []) { return ProposalTexts.notNow(reason) }
        return await draftFixes.refusal(of: push, on: pr, checked: checked, shown: shown)
    }

    package func push(
        _ push: SentPush, on pr: PRKey, sends: Bool
    ) async throws(PushRefusal) -> CommitID {
        try await draftFixes.push(push, on: pr, sends: sends)
    }

    package func landed(_ push: SentPush, on pr: PRKey) async {
        await draftFixes.landed(push, on: pr)
    }

    package func asked(_ people: [AskedReviewer], for commit: CommitID, on pr: PRKey) async {
        await store.asked(people, for: commit, on: pr)
    }

    package func askedAlready(for commit: CommitID, on pr: PRKey) -> Set<String> {
        store.askedAlready(for: commit, on: pr)
    }
}

// Rounds and submissions share these, so neither asks somebody the other has asked for the same
// commit (ReviewerRules.reviewersToAsk, Submitter.find).
extension ReviewsStore {
    func asked(_ people: [AskedReviewer], for commit: CommitID, on pr: PRKey) async {
        await update { state in
            for person in people {
                state.prs[pr, default: PRState()].askedReviewers[person.login] = commit
            }
        }
    }

    func askedAlready(for commit: CommitID, on pr: PRKey) -> Set<String> {
        Set((state.prs[pr]?.askedReviewers ?? [:]).filter { $0.value == commit }.keys)
    }
}

extension ReviewRounds {
    // You gave the commit of a fix another message. Its card and the draft go on with
    // that one, as the change is the same. The answer is why it couldn't, in words, or nil.
    package func rewordFix(
        _ commit: CommitID, to message: String, on pr: PRKey
    ) async -> String? {
        let items = store.state.prs[pr].map { ProposalRules.sharing(commit, in: $0) } ?? []
        guard !items.isEmpty else { return ProposalTexts.notNow(.changed) }
        if let busy = applyRefusal(pr, items: Set(items)) { return ProposalTexts.notNow(busy) }
        // A stopped Apply has the old message saved with its writes.
        if store.state.prs[pr]?.outbox != nil { return ProposalTexts.notNow(.unsentWrites) }
        // A longer one couldn't be read back from the file.
        if message.utf16.count > RequestResult.maxMessage { return ProposalTexts.messageTooLong }
        return await draftFixes.reword(commit, to: message, on: pr)
            ? nil : ProposalTexts.couldntSaveMessage
    }
}

@MainActor
final class DraftFixes {
    private let store: ReviewsStore
    private let github: GitHubClient
    private let repos: RepoStore
    private let writes: RoundWrites
    private let checks: ApplyChecks
    private let now: () -> Date
    // The setting "Sign commits through GitHub" now. The push keeps it.
    private let signed: () -> Bool
    private let changed: () -> Void

    init(
        store: ReviewsStore, github: GitHubClient, repos: RepoStore, writes: RoundWrites,
        checks: ApplyChecks, now: @escaping () -> Date, signed: @escaping () -> Bool,
        changed: @escaping () -> Void
    ) {
        self.store = store
        self.github = github
        self.repos = repos
        self.writes = writes
        self.checks = checks
        self.now = now
        self.signed = signed
        self.changed = changed
    }

    // The same change in a commit with another message, which takes the old one's place on every
    // card that holds it. False when that couldn't be made or saved.
    func reword(_ commit: CommitID, to message: String, on pr: PRKey) async -> Bool {
        func holds(_ commit: CommitID) -> HeldChange? {
            for question in (store.state.prs[pr]?.questions ?? [:]).values {
                if case .change(let held) = question.ask, held.commit == commit { return held }
            }
            return nil
        }
        guard let held = holds(commit),
            let made = try? await HeldChanges(git: repos.git).reword(
                held, message: writes.commitMessage(message), pr: pr)
        else { return false }
        return await checks.replace(commit, with: made, pr) && holds(made.commit) != nil
    }

    // Each one is rebuilt on top of the ones before it, and only counts when its patch comes out as
    // you saw it (HeldChanges.rebuild). A CI fix goes first and is never rebuilt, since it's for
    // the failure of just that head.
    func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem> {
        let keeper = HeldChanges(git: repos.git)
        var changes: [HeldChange] = []
        for fix in fixes {
            guard let held = store.state.prs[pr]?.heldChange(of: fix.id) else {
                return .failure(.gone(fix.id))
            }
            switch await keeper.find(held.commit, pr: pr) {
            case .here: break
            case .gone: return .failure(.gone(fix.id))
            case .unread: return .failure(.notRead)
            }
            guard await keeper.isSame(fix.commit, as: held, pr: pr) else {
                return .failure(.changed(fix.id, Self.name(held)))
            }
            changes.append(held)
        }
        changes =
            changes.filter { $0.owner == CIHold.item }
            + changes.filter { $0.owner != CIHold.item }

        let whole: HeldChange
        do {
            var placed: [HeldChange] = []
            for held in changes {
                guard let next = try await place(held, on: head, after: placed.last, pr)
                else { return .failure(.doesNotFit(held.owner, Self.name(held))) }
                placed.append(next)
            }
            guard let first = placed.first else { return .failure(.notRead) }
            whole =
                placed.count == 1
                ? first
                : try await keeper.join(
                    placed, on: head, message: writes.commitMessage(Self.message(changes)), pr: pr)
        } catch {
            return .failure(.notRead)
        }
        let push = SentPush(
            from: head, to: whole.commit,
            fixes: changes.map {
                SentFix(id: $0.owner, commit: $0.commit, name: Self.name($0), paths: $0.paths)
            },
            message: whole.message, paths: whole.paths, isSigned: signed())
        let hit = await writes.outgoing().hit(whole, of: pr, in: repos)
        return .success(MadeFixes(draft: fixes, push: push, mayHold: hit))
    }

    // The change on the head, and then on the fixes before it, or nil when it isn't the same there.
    // An earlier fix that changes the heading above the lines, or makes a copy of them, keeps it
    // out too, as Git may have put it in another function. That can refuse a good one now and
    // then, which is better than a change in the wrong place.
    private func place(
        _ held: HeldChange, on head: CommitID, after last: HeldChange?, _ pr: PRKey
    ) async throws -> HeldChange? {
        let onHead = try await place(held, on: head, pr)
        guard let last, let onHead else { return onHead }
        let rebuilt = try await HeldChanges(git: repos.git).rebuild(
            onHead, onto: last.commit, pr: pr)
        if case .same(let change) = rebuilt { return change }
        return nil
    }

    // The change on the head as an Apply would put it there. With a head that was rewritten there's
    // nothing it surely belongs to any more.
    private func place(
        _ held: HeldChange, on head: CommitID, _ pr: PRKey
    ) async throws -> HeldChange? {
        let keeper = HeldChanges(git: repos.git)
        let message = writes.commitMessage(held.message)
        if held.base == head {
            return message == held.message
                ? held : try await keeper.reword(held, message: message, pr: pr)
        }
        let pusher = Pusher(git: repos.git, address: repos.clones.address(of: pr.repo))
        guard held.owner != CIHold.item, try await pusher.isAncestor(held.base, of: head, pr: pr)
        else { return nil }
        switch try await keeper.rebuild(held, onto: head, pr: pr, message: message) {
        case .same(let change): return change
        case .outOfDate: return nil
        }
    }

    // One message for all of them: the first one's subject with how many more there are, and then
    // each in full.
    private static func message(_ changes: [HeldChange]) -> String {
        let more = changes.count - 1
        let first = changes.first.map(name) ?? ""
        return (["\(first) and \(more) more"] + changes.map { $0.message.trimmed() })
            .joined(separator: "\n\n")
    }

    private static func name(_ held: HeldChange) -> String {
        held.message.trimmed().split(separator: "\n").first.map(String.init) ?? ""
    }

    // Everything that stands before the push of an Apply, in the same order. What it finds goes on
    // the card as well, so the two never say different things.
    func refusal(
        of push: SentPush, on pr: PRKey, checked: Set<NodeID>, shown new: [NodeID: Date]
    ) async -> String? {
        checks.shown.merge(new) { max($0, $1) }
        var changes: [HeldChange] = []
        for fix in push.fixes {
            guard let held = store.state.prs[pr]?.heldChange(of: fix.id), held.commit == fix.commit
            else { return ProposalTexts.fixesChanged }
            changes.append(held)
        }
        for held in changes {
            do throws(ApplyStop) {
                try await checks.checkHeld(held, pr)
            } catch {
                return await words(error, held, pr)
            }
        }
        guard let first = changes.first else { return ProposalTexts.fixesChanged }
        let full: FullPR
        do throws(ApplyStop) {
            full = try await checks.read(pr)
            try checks.check(full)
        } catch {
            return await words(error, first, pr)
        }
        // Each by itself, or one that's still needed would take along one that isn't.
        let open = Set(full.prThreads.filter { $0.resolved == false }.map(\.id))
        for held in changes {
            do throws(ApplyStop) {
                let items = ProposalRules.sharing(
                    held.commit, in: store.state.prs[pr] ?? PRState())
                guard !items.isEmpty else { throw .end(.notNow(.changed)) }
                let own = checked.intersection(open).intersection(items)
                try await checks.checkNeeded(
                    items.filter { !own.contains($0) }, full, pr, isNeeded: !own.isEmpty)
            } catch {
                let said = await words(error, held, pr)
                return changes.count == 1
                    ? said : "\(FixProblem.quoted(Self.name(held))): \(said)"
            }
        }
        for held in changes {
            do throws(ApplyStop) {
                _ = try await checks.checkCI(held, pr)
            } catch {
                return await words(error, held, pr)
            }
        }
        return nil
    }

    private func words(_ stop: ApplyStop, _ held: HeldChange, _ pr: PRKey) async -> String {
        let end =
            switch stop {
            case .end(let end): end
            case .outOfDate: await checks.outOfDate(held.commit, pr)
            case .lost: await checks.lost(held.commit, pr)
            }
        return switch end {
        case .failed(let text): text
        case .noWorkflowScope: ProposalTexts.noWorkflowScope
        case .notNow(let reason): ProposalTexts.notNow(reason)
        case .lost(let lost): ProposalTexts.ciFixLost(lost)
        case .done, .outOfDate, .ticketFailed, .ticketDoubtful: ProposalTexts.fixesChanged
        }
    }

    func push(
        _ push: SentPush, on pr: PRKey, sends: Bool
    ) async throws(PushRefusal) -> CommitID {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await HeadQueries.read(pr, client: github)
        } catch {
            throw .git(error.message)
        }
        guard let target = PushTarget(read) else { throw .target }
        return try await writes.push(
            push.to, head: push.from, paths: push.paths, signed: push.isSigned, pr: pr,
            target: target, onMove: .stop, sends: sends
        ).commit
    }

    func landed(_ push: SentPush, on pr: PRKey) async {
        let commits = Set(push.fixes.map(\.commit))
        let isHeld = store.state.prs[pr]?.questions.values.contains { question in
            guard case .change(let held) = question.ask else { return false }
            return commits.contains(held.commit)
        }
        guard isHeld == true else { return }
        let time = now()
        await store.update { $0.prs[pr]?.landed(commits, as: push.to, at: time) }
        changed()
        // Only theirs, as a round can be holding new ones right now.
        await HeldChanges(git: repos.git).drop(commits, of: pr)
    }
}
