// The last read of the pull requests in the list and their comparisons (docs/behaviour/
// review-window.md, "What's read"), and whose they are. The app keeps it, so it's all still there
// when the window opens again.
import BifrostFoundation
import BifrostReviews
import Foundation

@MainActor
package final class KeptFacts {
    static let most = 100

    // A read that worked, the look at GitHub it was for, and what the list said then.
    struct Read<Value> {
        var reading: Reading<Value>
        var at: Date
        var poll: Date?
        var stamp: PRQueueRow.Stamp?
        // Something has been changed or gone wrong since.
        var isOld = false

        // Nothing that the list knows of has happened since.
        func holds(for stamp: PRQueueRow.Stamp?) -> Bool { !isOld && self.stamp == stamp }
    }

    // What a comparison was made for. Your newest review and the account are in it, as another one
    // of those makes another comparison.
    struct Question: Equatable {
        var pr: PRKey
        var scope: ReviewScope
        var review: LastReview
        var account: String?
    }

    // The commits it's of, and what came.
    struct Compared {
        var question: Question
        var now: PRNow
        var comparison: Comparison
    }

    struct Entry {
        let pr: PRKey
        var head: Read<PRHead>?
        var talk: Read<FullPR>?
        // One for each scope.
        var compared: [Compared] = []
    }

    // The one you were in or that was read last is at the end.
    private var entries: [Entry] = []
    // Another account may not even see the same pull requests.
    package private(set) var account: String?

    package init() {}

    subscript(_ pr: PRKey) -> Entry? { entries.last { $0.pr == pr } }

    var count: Int { entries.count }

    func change(_ pr: PRKey, _ change: (inout Entry) -> Void) {
        if let at = entries.firstIndex(where: { $0.pr == pr }) { change(&entries[at]) }
    }

    // Makes it the newest one. The oldest goes when there are too many.
    @discardableResult
    func touch(_ pr: PRKey) -> Entry {
        let at = entries.firstIndex { $0.pr == pr }
        let entry = at.map { entries.remove(at: $0) } ?? Entry(pr: pr)
        entries.append(entry)
        if entries.count > Self.most { entries.removeFirst(entries.count - Self.most) }
        return entry
    }

    func compared(_ question: Question) -> Compared? {
        self[question.pr]?.compared.first { $0.question == question }
    }

    // How many pull requests have a comparison.
    var comparedCount: Int { entries.count { !$0.compared.isEmpty } }

    // In the place of the one before, and of the ones for an older review. Coming back gives the
    // files Git was too slow for another try, and so it does your review when that couldn't be
    // compared, so neither of those stays.
    func keep(_ new: Compared) {
        let (question, made) = (new.question, new.comparison)
        guard question.account == account else { return }
        if self[question.pr] == nil { touch(question.pr) }
        change(question.pr) { entry in
            entry.compared.removeAll {
                $0.question.scope == question.scope || $0.question.review != question.review
            }
            let isWhole =
                made.notShown.isEmpty && (question.scope == .all || made.says != .couldntCompare)
            if isWhole { entry.compared.append(new) }
        }
    }

    func drop(_ isGone: (PRKey) -> Bool) { entries.removeAll { isGone($0.pr) } }

    // True when it's somebody else's now, and then nothing stays. The list has no account while
    // Bifrost asks who it is, which changes nothing.
    func belongs(to new: String?) -> Bool {
        guard let new = new?.lowercased(), new != account else { return false }
        let isOther = account != nil
        account = new
        if isOther { entries = [] }
        return isOther
    }
}
