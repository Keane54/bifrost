// What Bifrost does about a held CI fix that isn't pushed yet, or may be, by a fresh read of the
// head and a look on the branch (docs/behaviour/reviews.md, "CI"). ApplyChecks reads and asks here,
// ProposalApply asks here for a kept Apply, and both do what the answer says.
import BifrostFoundation

enum CIApplyRule {
    // What GitHub says about the fix. While the same failure still stands, the look is left out.
    enum Now: Sendable, Equatable {
        // The same failure still stands.
        case needed(HeadRead)
        // The fix is on the branch, as this commit, and only needs recording.
        case landed(HeadRead, CommitID)
        // The writes refuse the PR, and say why.
        case goes(HeadRead)
        // The head passed or moved, and the fix isn't on the branch.
        case over
        // GitHub doesn't say the failure still stands, and the fix isn't on the branch.
        case unclear(CIHoldReason, HeadRead)
        // The PR can't be read.
        case unread
        // The branch can't be read, and the same failure isn't there or the fix may be on it. over:
        // the head passed or moved.
        case unseen(PushRefusal, CIHoldReason, HeadRead, over: Bool)
    }

    // What a look on the branch found: the fix as a commit there, or that it isn't there.
    typealias Look = Result<CommitID?, PushRefusal>

    // By the read alone, or nil when the branch has to be looked at first. looks: look whatever CI
    // says, for a fix whose push had begun.
    static func now(_ read: HeadRead, base: CommitID, mark: CIMark?, looks: Bool) -> Now? {
        guard read.state == .open, PushTarget(read) != nil else { return .goes(read) }
        return need(read, base, mark) == .needed && !looks ? .needed(read) : nil
    }

    static func now(_ read: HeadRead, base: CommitID, mark: CIMark?, look: Look) -> Now {
        let need = need(read, base, mark)
        let why = need == .unsettled ? CIHoldReason.running : .cantTell
        switch look {
        case .success(let made?): return .landed(read, made)
        case .failure(let refusal): return .unseen(refusal, why, read, over: need == .over)
        case .success(nil): break
        }
        return switch need {
        case .needed: .needed(read)
        case .over: .over
        case .otherFailure, .unsettled, .unknown: .unclear(why, read)
        }
    }

    // A head that moved off the commit the fix was made for has nothing left of its failure.
    private static func need(_ read: HeadRead, _ base: CommitID, _ mark: CIMark?) -> CINeed {
        let failure = mark?.handledHead == base ? mark?.handled ?? [] : []
        return read.head == base ? CIRule.need(read.checks, for: failure) : .over
    }

    // What a click on Apply or Try again does.
    enum Click: Sendable, Equatable {
        // By this read, or with no read the writes read the PR themselves.
        case go(HeadRead?)
        case outOfDate
        // The card has to say this first. A click on a card that says it already goes.
        case say(CIHoldReason, HeadRead?)
        case fail(PushRefusal)
    }

    static func click(_ now: Now) -> Click {
        switch now {
        case .needed(let read), .goes(let read), .landed(let read, _): .go(read)
        case .over: .outOfDate
        case .unclear(let why, let read): .say(why, read)
        case .unread: .say(.cantTell, nil)
        case .unseen(let refusal, _, _, over: true): .fail(refusal)
        case .unseen(_, let why, let read, over: false): .say(why, read)
        }
    }

    // What a kept Apply does when it goes on by itself.
    enum Kept: Sendable, Equatable {
        case go(HeadRead)
        case outOfDate
        // Back to its card, with what CI does now.
        case takeBack(CIHoldReason?)
        // GitHub can't be read, so the next poll tries again.
        case wait
    }

    // The click it came from can be hours old, so only the same failure lets it go, and only while
    // its push hadn't begun: one that may have gone never goes a second time without a click.
    static func kept(_ now: Now, began: Bool) -> Kept {
        switch now {
        case .needed where began: .takeBack(nil)
        case .needed(let read), .goes(let read), .landed(let read, _): .go(read)
        case .over: .outOfDate
        case .unclear(let why, _): .takeBack(why)
        case .unread, .unseen: .wait
        }
    }
}
