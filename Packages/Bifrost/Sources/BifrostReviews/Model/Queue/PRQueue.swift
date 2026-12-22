// The list of pull requests in the review window (docs/behaviour/review-window.md, "The list").
// Each pull request is in it once, in the first group that fits, with the reason it's there.
import Foundation

package enum PRGroup: Sendable, CaseIterable {
    case needsAttention, readyToMerge, waiting, reviewed
    // These two start folded, below the four that matter.
    case snoozed, closed

    package var title: String {
        switch self {
        case .needsAttention: "Needs attention"
        case .readyToMerge: "Ready to merge"
        case .waiting: "Waiting"
        case .reviewed: "Reviewed"
        case .snoozed: "Snoozed"
        case .closed: "Closed"
        }
    }

    package var startsFolded: Bool { self == .snoozed || self == .closed }
}

// Why a pull request is where it is, and since when, if that's known.
package struct PRReason: Sendable, Hashable {
    package var text: String
    package var at: Date?

    package init(_ text: String, at: Date? = nil) {
        self.text = text
        self.at = at
    }

    // "Review requested · 40m ago".
    package func line(now: Date, zone: TimeZone = .current) -> String {
        guard let at else { return text }
        return "\(text) \u{00b7} \(ShortTime.text(at, now: now, zone: zone))"
    }
}

package struct PRQueueRow: Sendable, Hashable, Identifiable {
    package enum Mark: Sendable, Hashable {
        case failed, running
    }

    // What the row's own menu offers, apart from opening it on GitHub.
    package enum Action: Sendable, Hashable {
        case review, cancelReview, snooze, endSnooze, clear
    }

    package var id: PRKey
    package var group: PRGroup
    package var title: String
    // Empty when Bifrost doesn't know it. The row says "You" for your own.
    package var author: String
    package var isYours: Bool
    package var reason: PRReason
    // The other reasons it needs you, for the tooltip.
    package var others: [PRReason]
    package var mark: Mark?
    // An agent is on it. It stays in its group, as whose move it is hasn't changed.
    package var isWorking: Bool
    // Its reason is newer than the last time you had it open.
    package var isNew: Bool
    package var actions: [Action]

    package init(
        id: PRKey, group: PRGroup, title: String, author: String = "", isYours: Bool = false,
        reason: PRReason, others: [PRReason] = [], mark: Mark? = nil, isWorking: Bool = false,
        isNew: Bool = false, actions: [Action] = []
    ) {
        self.id = id
        self.group = group
        self.title = title
        self.author = author
        self.isYours = isYours
        self.reason = reason
        self.others = others
        self.mark = mark
        self.isWorking = isWorking
        self.isNew = isNew
        self.actions = actions
    }
}

package struct PRQueue: Sendable, Equatable {
    package struct Group: Sendable, Equatable {
        package var id: PRGroup
        package var rows: [PRQueueRow]
    }

    // All six, in their order, the empty ones too.
    package private(set) var groups: [Group]
    // GitHub gave a part of the list, so a count is "at least".
    package var isPart: Bool

    package init(_ rows: [PRQueueRow] = [], isPart: Bool = false) {
        groups = PRGroup.allCases.map { group in
            Group(id: group, rows: rows.filter { $0.group == group })
        }
        self.isPart = isPart
    }

    package var rows: [PRQueueRow] { groups.flatMap(\.rows) }

    package subscript(_ pr: PRKey) -> PRQueueRow? { rows.first { $0.id == pr } }

    // The one number of the list. A row that's held in its old place counts where it belongs.
    package var attention: String {
        let count = rows.count { $0.group == .needsAttention }
        return isPart ? "\(count)+" : "\(count)"
    }

    // The queue of now with each row where it was shown, for as long as the pointer is over the
    // list. The texts are the new ones, a row that's gone leaves, and a new one comes last in its
    // group.
    package func holding(_ shown: PRQueue) -> PRQueue {
        let now = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
        let placed = Set(shown.rows.map(\.id))
        var held = self
        held.groups = shown.groups.map { group in
            let kept = group.rows.compactMap { now[$0.id] }
            let new = rows.filter { $0.group == group.id && !placed.contains($0.id) }
            return Group(id: group.id, rows: kept + new)
        }
        return held
    }

    // The rows with every word of the text in their title, author, repository or number.
    package func matching(_ text: String) -> PRQueue {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return self }
        var found = self
        found.groups = groups.map { group in
            Group(
                id: group.id,
                rows: group.rows.filter { row in
                    let who = row.isYours ? "You \(row.author)" : row.author
                    let all = "\(row.id.text) \(row.title) \(who)"
                    return words.allSatisfy { all.localizedCaseInsensitiveContains($0) }
                })
        }
        return found
    }
}
