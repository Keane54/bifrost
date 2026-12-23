// What stands in the way of a merge and what doesn't any more, for the side of Overview
// (docs/behaviour/review-window.md, "Overview"). Each one says how it is now, never what's asked
// for, and what GitHub hasn't answered is unknown and never looks met. GitHub doesn't tell Bifrost
// the rules of the target branch, so a rule only shows once it's in the way.
import BifrostReviews
import Foundation

package struct MergeNeed: Sendable, Equatable, Identifiable {
    // In the order they're listed.
    package enum State: Int, Sendable {
        // Broken, waiting for somebody, on its way, not known, and met.
        case failed, open, running, unknown, passed
    }

    package var state: State
    package var text: String
    package var detail: String?
    // It takes you to Checks.
    package var opensChecks = false
    // It hasn't passed and doesn't have to, so it isn't what blocks the merge.
    package var isOptional = false
    package var id: String { text }

    package init(
        _ state: State, _ text: String, _ detail: String? = nil, opensChecks: Bool = false,
        isOptional: Bool = false
    ) {
        self.state = state
        self.text = text
        self.detail = detail
        self.opensChecks = opensChecks
        self.isOptional = isOptional
    }

    // Nothing once it's merged or closed.
    package static func all(
        _ head: PRHead, talk: Reading<FullPR>?, viewer: String, listed: MergeNeed? = nil,
        listedConflict: MergeNeed? = nil
    ) -> [MergeNeed] {
        guard head.read.state == .open else { return [] }
        var needs = [
            conflicts(head, listedConflict), checks(head, listed), changes(head, talk, viewer),
            approvals(head, talk, viewer),
        ].compactMap(\.self)
        if head.status == .behind { needs.append(MergeNeed(.open, "Behind \(head.read.baseRef)")) }
        // GitHub doesn't say why, so this is only there when nothing above can be the reason.
        if head.status == .blocked,
            !needs.contains(where: { $0.state != .passed && !$0.isOptional })
        {
            needs.append(MergeNeed(.open, "Blocked on GitHub", "GitHub doesn\u{2019}t say why"))
        }
        // While the conflicts aren't known either, their line says it.
        if head.read.mergeable == .mergeable {
            switch head.status {
            case .unknown: needs.append(MergeNeed(.running, "Waiting for GitHub"))
            case nil: needs.append(MergeNeed(.unknown, "Merge status unavailable"))
            default: break
            }
        }
        return needs.enumerated().sorted {
            ($0.element.state.rawValue, $0.offset) < ($1.element.state.rawValue, $1.offset)
        }.map(\.element)
    }

    private static func conflicts(_ head: PRHead, _ listed: MergeNeed?) -> MergeNeed {
        if head.read.mergeable == .conflicting || head.status == .dirty {
            return MergeNeed(.failed, "Conflicts with \(head.read.baseRef)")
        }
        return switch head.read.mergeable {
        case .mergeable: MergeNeed(.passed, "No conflicts")
        case .unknown: MergeNeed(.running, "Checking for conflicts\u{2026}")
        case .conflicting, nil: listed ?? MergeNeed(.unknown, "Conflict status unavailable")
        }
    }

    // MARK: - The checks

    // How many of the required ones, or of the others, are how.
    private struct Count {
        var failed = 0
        var running = 0
        var unknown = 0

        init(_ checks: [HeadCheck]) {
            for check in checks {
                switch check.outcome {
                case .failed: failed += 1
                case .running: running += 1
                case .other: unknown += 1
                case .passed: break
                }
            }
        }
    }

    // Nothing when there are none. A tick needs every check, or GitHub's own word that it can be
    // merged. A required check that hasn't started isn't always in the list, so the list on its own
    // never says that all of the required ones passed.
    // listed: what the list knows about them, for when this read says nothing.
    private static func checks(_ head: PRHead, _ listed: MergeNeed?) -> MergeNeed? {
        let checks = head.read.checks
        let state = CIState(checks)
        if state == nil, checks.verdict == .noChecks { return nil }
        let isWhole = checks.onHead && !checks.cut && !checks.checks.isEmpty
        let isKnown = isWhole && checks.checks.allSatisfy { $0.need != .notKnown }
        let required = Count(isKnown ? checks.checks.filter { $0.need == .required } : [])
        let optional = Count(isKnown ? checks.checks.filter { $0.need == .notRequired } : [])
        func line(
            _ state: State, _ text: String, _ detail: String?..., isOptional: Bool = false
        ) -> MergeNeed {
            let detail = detail.compactMap(\.self).joined(separator: ", ")
            return MergeNeed(
                state, text, detail.isEmpty ? nil : detail, opensChecks: true,
                isOptional: isOptional)
        }
        let optionalFailed = optional.failed > 0 ? "\(optional.failed) optional failed" : nil
        if required.failed > 0 {
            return line(
                .failed, "\(count(required.failed, "required check")) failed", optionalFailed,
                required.running > 0 ? "\(required.running) running" : nil)
        }
        switch head.status {
        case .clean, .hasHooks, .unstable:
            if state == .passed, isWhole { return line(.passed, "All checks passed") }
            return line(.passed, "All required checks passed", optionalFailed)
        default: break
        }
        if required.running > 0 {
            return line(
                .running, "\(count(required.running, "required check")) running", optionalFailed)
        }
        // What's failed or running isn't required then, and the rest can't be told.
        if isKnown, required.unknown == 0, optional.failed + optional.running > 0,
            state == .failing && optional.failed > 0 || state == .running && optional.running > 0
        {
            return optional.failed > 0
                ? line(
                    .open, "\(count(optional.failed, "optional check")) failed", isOptional: true)
                : line(
                    .running, "\(count(optional.running, "optional check")) running",
                    isOptional: true)
        }
        return switch state {
        case .failing: line(.failed, PRText.checks(checks))
        case .running: line(.running, PRText.checks(checks))
        // Only the ones in the list, as one that hasn't started may be missing from it.
        case .passed where isWhole && required.unknown == 0: line(.passed, PRText.checks(checks))
        case .passed: line(.unknown, "Not all checks could be read")
        case nil: listed ?? line(.unknown, PRText.checks(checks))
        }
    }

    private static func count(_ count: Int, _ thing: String) -> String {
        "\(count) \(thing)\(count == 1 ? "" : "s")"
    }

    // MARK: - The reviews

    // Nothing while they're on their way.
    private static func changes(
        _ head: PRHead, _ talk: Reading<FullPR>?, _ viewer: String
    ) -> MergeNeed? {
        let who = people(talk, .changesRequested, viewer)
        if head.decision == .changesRequested || !who.isEmpty {
            return MergeNeed(.open, "Changes requested", who.isEmpty ? nil : "By \(joined(who))")
        }
        // GitHub wouldn't call it approved with one of those open.
        let none = MergeNeed(.passed, "No changes requested")
        if head.decision == .approved { return none }
        return switch talk {
        case nil: nil
        case .whole: none
        case .part, .unread: MergeNeed(.unknown, "Review status unavailable")
        }
    }

    // GitHub says that a review is still required and not what for: it can be a number of approvals
    // or a certain person. So once somebody has approved, it doesn't say that one more would do.
    // Nothing when GitHub asks for none.
    private static func approvals(
        _ head: PRHead, _ talk: Reading<FullPR>?, _ viewer: String
    ) -> MergeNeed? {
        let who = people(talk, .approved, viewer)
        switch head.decision {
        case .approved:
            return MergeNeed(.passed, "Approved", who.isEmpty ? nil : "By \(joined(who))")
        case .reviewRequired:
            if !who.isEmpty {
                return MergeNeed(.open, "Review required", count(who.count, "approval"))
            }
            if case .whole? = talk { return MergeNeed(.open, "Approval required") }
            return MergeNeed(.open, "Review required")
        case .changesRequested: return nil
        case nil:
            return head.isPart ? MergeNeed(.unknown, "Approval status unavailable") : nil
        }
    }

    private static func people(
        _ talk: Reading<FullPR>?, _ state: ReviewState, _ viewer: String
    ) -> [String] {
        (talk?.value?.decisions ?? []).filter { $0.state == state }
            .map { $0.login.lowercased() == viewer.lowercased() ? "you" : $0.login }
    }

    static func joined(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }
}

// Who has decided and who's been asked, each once.
package struct Reviewer: Sendable, Equatable, Identifiable {
    package var name: String
    package var says: String
    // The commit it was about, when there have been others since.
    package var commit: String?
    package var id: String { name }

    package static func all(_ pr: FullPR, viewer: String) -> [Reviewer] {
        func name(_ login: String) -> String {
            login.lowercased() == viewer.lowercased() ? "You" : login
        }
        let asked = Set(pr.requested)
        let decided = pr.decisions.filter { !asked.contains($0.login) }.compactMap { one in
            word(one.state).map { word in
                let review = pr.reviews.filter {
                    $0.author.login == one.login && $0.state == one.state
                }.max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
                let commit = review?.commit.flatMap {
                    $0 == pr.headSHA.description ? nil : String($0.prefix(7))
                }
                return Reviewer(name: name(one.login), says: word, commit: commit)
            }
        }
        return decided + pr.requested.map { Reviewer(name: name($0), says: "Requested") }
    }

    private static func word(_ state: ReviewState) -> String? {
        switch state {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .commented: "Commented"
        case .dismissed: "Dismissed"
        case .pending: nil
        }
    }
}
