// What a conflict round decides between its steps (ConflictRound), as plain functions of what it
// has read. The round does the reading and the writing, asks here what comes next, and does that,
// so each rule can be tried with no git, no GitHub and no session.
import BifrostFoundation

enum ConflictRoundRule {
    // MARK: - The start

    // What a round does once it has read the head.
    enum Opening: Sendable, Equatable {
        // There's nothing here to resolve, or nobody lets the round, so it ends with no text.
        case quiet
        case failed(ConflictFailure)
        // Bifrost merges this base into this head.
        case merge(ConflictPair)
    }

    // clicked: the user asked for the round, so the setting and its consent (allowed) don't count.
    static func opening(
        _ read: HeadRead, viewer: String, clicked: Bool, allowed: Bool
    ) -> Opening {
        guard read.state == .open else { return .quiet }
        guard isYours(read, viewer) else { return .failed(.session(.notYours)) }
        guard !read.isFork else { return .failed(.session(.fork)) }
        // A click gets an answer. An automatic round just waits for a later poll.
        if clicked, read.mergeable != .conflicting, read.mergeable != .mergeable {
            return .failed(.notWorkedOut)
        }
        guard read.mergeable == .conflicting, let base = read.base, clicked || allowed else {
            return .quiet
        }
        return .merge(ConflictPair(head: read.head, base: base))
    }

    private static func isYours(_ read: HeadRead, _ viewer: String?) -> Bool {
        read.author.lowercased() == viewer?.lowercased()
    }

    // MARK: - The finished merge

    // Whether a merge on this head still has a place to go.
    enum Standing: Sendable, Equatable { case stands, over, notYours }

    // target: the branch it's a merge of, when a restart came in between and the pull request can
    // go into another one by now. isOpen: a click, or the setting and its consent.
    static func standing(
        _ read: HeadRead, on head: CommitID, target: String? = nil, viewer: String?, isOpen: Bool
    ) -> Standing {
        guard read.state == .open, read.head == head, isOpen else { return .over }
        guard isYours(read, viewer) else { return .notYours }
        return (target ?? read.baseRef) == read.baseRef ? .stands : .over
    }

    // What stands against pushing the merge without a click, or nil. Each closure gives nil when
    // git, GitHub or the disk couldn't be asked. The user's draft comes last, as it can change
    // during the reads.
    static func wait<Stop: Error>(
        for merge: KeptMerge, on head: CommitID,
        sides: () async throws(Stop) -> [OneSided]?, now: () async throws(Stop) -> MergeNow?,
        hasSubmission: () -> Bool?
    ) async throws(Stop) -> MergeWait? {
        // With no target nobody saved which branch it's the merge of.
        guard let target = merge.target, let sides = try await sides() else { return .notRead }
        if let side = sides.first { return .oneSided(side) }
        guard let now = try await now() else { return .notRead }
        if let wait = MergeWait.of(now, head: head, target: target) { return wait }
        guard let hasSubmission = hasSubmission() else { return .notRead }
        return hasSubmission ? .submission : nil
    }

    // MARK: - After a quit, and Push merge

    // What becomes of the merge of a round that was posting when Bifrost quit.
    enum Posted: Sendable, Equatable {
        case landed(CommitID)
        // It never goes again by itself, so it's kept for Push merge.
        case keep(ConflictFailure)
        // Nobody needs it any more.
        case over
        case notYours
    }

    static func posted(
        _ found: PushedLook, _ read: HeadRead, on head: CommitID, viewer: String?, isOpen: Bool
    ) -> Posted {
        switch found {
        case .yes(let commit): return .landed(commit)
        case .unknown: return .keep(.maybePushed)
        case .branchGone: return .over
        case .no:
            guard read.state == .open, read.head == head, read.mergeable != .mergeable, isOpen
            else { return .over }
            return viewer == nil || isYours(read, viewer) ? .keep(.notOnBranch) : .notYours
        }
    }

    // What Push merge does with the merge that's kept for the head.
    enum Click: Sendable, Equatable {
        case landed(CommitID)
        // It isn't there and still fits.
        case push
        // It doesn't fit any more, so a round makes another one.
        case startAfresh
        case over
        case failed(ConflictFailure)
    }

    // UNKNOWN is GitHub still working it out, so the merge may well be needed, as after a quit.
    static func click(
        on merge: KeptMerge, _ found: PushedLook, _ read: HeadRead, head: CommitID, viewer: String
    ) -> Click {
        switch found {
        case .yes(let commit): return .landed(commit)
        case .unknown: return .failed(.maybePushed)
        case .branchGone: return .over
        case .no:
            guard read.state == .open, read.head == head, read.mergeable != .mergeable,
                (merge.target ?? read.baseRef) == read.baseRef
            else { return .startAfresh }
            return isYours(read, viewer) ? .push : .failed(.session(.notYours))
        }
    }
}
