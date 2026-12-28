// The rules of the Reviewed and Closed tabs (docs/behaviour/reviews.md, "The rows"). Their rows
// come from the PRs Bifrost keeps until you clear them (ReviewedMarks.swift), not from the poll
// answer, so a PR stays after GitHub's search stops listing it. A kept PR that merged or closed
// goes to Closed and an open one to Reviewed, where it sits in the group of your verdict.
import BifrostFoundation
import Foundation

// What the rows of a group have in common: your verdict on Reviewed, and how they ended on Closed.
package enum KeptKind: Sendable, Hashable {
    case verdict(ReviewVerdict)
    case closure(PRClosure)

    init?(_ state: RowState) {
        switch state {
        case .reviewed(let verdict): self = .verdict(verdict)
        case .closed(let closure, _): self = .closure(closure)
        case .toReview, .mine: return nil
        }
    }

    // Its name in ui-state.json.
    package var foldName: String {
        switch self {
        case .verdict(let verdict): verdict.foldName
        case .closure(let closure): closure.rawValue
        }
    }

    package init?(foldName: String) {
        if let verdict = ReviewVerdict(foldName: foldName) {
            self = .verdict(verdict)
        } else if let closure = PRClosure(rawValue: foldName) {
            self = .closure(closure)
        } else {
            return nil
        }
    }
}

// One group of the Reviewed or the Closed tab, which the panel can fold.
package struct KeptGroup: Sendable, Equatable {
    package var kind: KeptKind
    package var rows: [ReviewRow]
}

extension ReviewRows {
    // The groups of the Reviewed tab from the top (user decision, 2026-12-07): the PRs you asked
    // to change, then the ones you commented on, as they're the ones you usually come back to,
    // and your approvals last.
    package static let groupOrder: [ReviewVerdict] = [.requestChanges, .comment, .approve]

    // The Reviewed rows: the open kept PRs, in the order of the groups and then the newest update
    // first. A PR with a For review row (excluding) stays there instead, so a re-request moves it
    // back, and an ignored repository has no row.
    package static func reviewed(
        _ state: ReviewsState, _ config: ReviewsConfig, excluding: Set<PRKey>, now: Date
    ) -> [ReviewRow] {
        ReviewedRules.openRows(state, config, excluding: excluding, now: now)
    }

    // The Closed rows: the kept PRs that merged or closed, the newest close first, with the same
    // exclusions as Reviewed.
    package static func closed(
        _ state: ReviewsState, _ config: ReviewsConfig, excluding: Set<PRKey>, now: Date
    ) -> [ReviewRow] {
        ReviewedRules.closedRows(state, config, excluding: excluding, now: now)
    }

    // The rows of Reviewed or Closed split into their groups, by verdict in groupOrder and then
    // merged before closed, keeping the order of the rows inside each one. A kind with no row has
    // no group, and a row of another tab goes nowhere.
    package static func groups(_ rows: [ReviewRow]) -> [KeptGroup] {
        let kinds = groupOrder.map(KeptKind.verdict) + [.closure(.merged), .closure(.closed)]
        return kinds.compactMap { kind in
            let shown = rows.filter { KeptKind($0.state) == kind }
            return shown.isEmpty ? nil : KeptGroup(kind: kind, rows: shown)
        }
    }
}

enum ReviewedRules {
    // One kept PR with its mark.
    private typealias Kept = (key: PRKey, mark: ReviewedMark)

    static func openRows(
        _ state: ReviewsState, _ config: ReviewsConfig, excluding: Set<PRKey>, now: Date
    ) -> [ReviewRow] {
        let open = keptPRs(state, config, excluding: excluding).filter { $0.mark.closure == nil }
        // The group, then the newest update, then the key, so the order never depends on the
        // order of the map.
        let sorted = open.sorted { left, right in
            let leftGroup = group(left.mark.verdict)
            let rightGroup = group(right.mark.verdict)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            if left.mark.updatedAt != right.mark.updatedAt {
                return left.mark.updatedAt > right.mark.updatedAt
            }
            return left.key < right.key
        }
        return sorted.map { key, mark in
            ReviewRow(
                id: key, state: .reviewed(mark.verdict), repo: key.repo.name, title: mark.title,
                notes: [mark.author, RowText.reviewedAge(mark.reviewedAt, now: now)],
                since: RowText.since(mark.since),
                status: RowText.verdict(mark.verdict, isDismissed: mark.isDismissed, now: now))
        }
    }

    // A Closed row's age and its place both go by when it merged or closed. A kept PR with a
    // closure but no time for it falls back to its last update, which is when GitHub closed it
    // or later.
    static func closedRows(
        _ state: ReviewsState, _ config: ReviewsConfig, excluding: Set<PRKey>, now: Date
    ) -> [ReviewRow] {
        let shut = keptPRs(state, config, excluding: excluding).compactMap {
            pr -> (pr: Kept, closure: PRClosure, closedAt: Date)? in
            guard let closure = pr.mark.closure else { return nil }
            return (pr: pr, closure: closure, closedAt: pr.mark.closedAt ?? pr.mark.updatedAt)
        }
        let sorted = shut.sorted { left, right in
            if left.closedAt != right.closedAt { return left.closedAt > right.closedAt }
            return left.pr.key < right.pr.key
        }
        return sorted.map { pr, closure, closedAt in
            ReviewRow(
                id: pr.key, state: .closed(closure, pr.mark.verdict), repo: pr.key.repo.name,
                title: pr.mark.title, review: RowText.closure(closure),
                notes: [pr.mark.author, RowText.age(RowText.span(since: closedAt, now: now))],
                status: RowText.verdict(
                    pr.mark.verdict, isDismissed: pr.mark.isDismissed, now: now))
        }
    }

    // The kept PRs that can have a row: not on For review and not in an ignored repository.
    private static func keptPRs(
        _ state: ReviewsState, _ config: ReviewsConfig, excluding: Set<PRKey>
    ) -> [Kept] {
        state.reviewed.compactMap { key, mark -> Kept? in
            guard !excluding.contains(key), !IgnoreRule.matches(config.ignore, key.repo) else {
                return nil
            }
            return (key: key, mark: mark)
        }
    }

    private static func group(_ verdict: ReviewVerdict) -> Int {
        ReviewRows.groupOrder.firstIndex(of: verdict) ?? ReviewRows.groupOrder.count
    }
}
