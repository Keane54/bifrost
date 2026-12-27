// What stands in the way of a merge and what doesn't any more, for the first row of Overview
// (docs/behaviour/review-window.md, "The rows"). Each one says how it is now, never what's asked
// for, and what GitHub hasn't answered is unknown and never looks met. GitHub doesn't tell Bifrost
// the rules of the target branch, so a rule only shows once it's in the way.
import BifrostReviews
import Foundation

package struct MergeNeed: Sendable, Equatable, Identifiable {
    // In the order they're listed.
    package enum State: Int, Sendable {
        // Broken, worth a look, waiting for an approval, on its way, not known, met, and left out.
        case failed, warning, approval, running, unknown, passed, skipped
    }

    // What it's about, where that leads somewhere or has a place of its own.
    package enum About: Sendable {
        case checks, changes, approval, conversations, draft, behind
    }

    package var state: State
    package var text: String
    package var detail: String?
    package var about: About?
    // It hasn't passed and doesn't have to, so it isn't what blocks the merge.
    package var isOptional = false
    // It starts with the name of a check, which is written as it is.
    package var isNamed = false
    package var id: String { text }

    package init(
        _ state: State, _ text: String, _ detail: String? = nil, about: About? = nil,
        isOptional: Bool = false
    ) {
        self.state = state
        self.text = text
        self.detail = detail
        self.about = about
        self.isOptional = isOptional
    }

    // Nothing once it's merged or closed.
    package static func all(
        _ head: PRHead, talk: Reading<FullPR>?, viewer: String, listed: MergeNeed? = nil,
        listedConflict: MergeNeed? = nil
    ) -> [MergeNeed] {
        guard head.read.state == .open else { return [] }
        var needs = [conflicts(head, listedConflict)] + checks(head, listed)
        needs += [changes(head, talk, viewer), approvals(head, talk, viewer), open(talk)]
            .compactMap(\.self)
        if head.status == .draft {
            needs.append(MergeNeed(.warning, "Still a draft", about: .draft))
        }
        if head.status == .behind {
            needs.append(MergeNeed(.warning, "Behind \(head.read.baseRef)", about: .behind))
        }
        // GitHub doesn't say why, so this is only there when nothing above can be the reason.
        if head.status == .blocked,
            !needs.contains(where: { $0.state != .passed && !$0.isOptional })
        {
            needs.append(MergeNeed(.warning, "Blocked on GitHub", "GitHub doesn\u{2019}t say why"))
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
    private static func checks(_ head: PRHead, _ listed: MergeNeed?) -> [MergeNeed] {
        let checks = head.read.checks
        let state = CIState(checks)
        if state == nil, checks.verdict == .noChecks { return [] }
        let isWhole = checks.onHead && !checks.cut && !checks.checks.isEmpty
        let isKnown = isWhole && checks.checks.allSatisfy { $0.need != .notKnown }
        let required = Count(isKnown ? checks.checks.filter { $0.need == .required } : [])
        let optional = Count(isKnown ? checks.checks.filter { $0.need == .notRequired } : [])
        let skipped = isWhole ? checks.checks.count(where: \.isSkipped) : 0
        func line(
            _ state: State, _ text: String, _ detail: String? = nil, isOptional: Bool = false
        ) -> MergeNeed {
            MergeNeed(state, text, detail, about: .checks, isOptional: isOptional)
        }
        var lines: [MergeNeed] = []
        if optional.failed > 0 {
            let names = failed(checks, .notRequired)
            var need = line(
                .warning, names ?? "\(count(optional.failed, "optional check")) failed",
                "Not required to merge", isOptional: true)
            need.isNamed = names != nil
            lines.append(need)
        }
        if skipped > 0 {
            // It's as good as passed.
            lines.append(
                line(.skipped, "\(count(skipped, "check")) skipped", isOptional: true))
        }
        if required.running > 0 {
            lines.append(line(.running, "\(count(required.running, "check")) running"))
        }
        if required.failed > 0 {
            let names = failed(checks, .required)
            var need = line(.failed, names ?? "\(count(required.failed, "check")) failed")
            need.isNamed = names != nil
            return lines + [need]
        }
        switch head.status {
        case .clean, .hasHooks, .unstable:
            if state == .passed, isWhole {
                if skipped == 0 { return lines + [line(.passed, "All checks passed")] }
                if skipped == checks.checks.count { return lines }
                return lines + [line(.passed, PRText.checks(checks))]
            }
            // What failed or still runs doesn't stop the merge then, but it's there all the same.
            if state == .failing, optional.failed == 0 {
                lines.append(
                    line(
                        .warning, PRText.checks(checks), "Not required to merge", isOptional: true))
            } else if state == .running, required.running == 0 {
                lines.append(
                    line(.running, running(optional) ?? PRText.checks(checks), isOptional: true))
            }
            return lines + [line(.passed, "All required checks passed")]
        default: break
        }
        if required.running > 0 { return lines }
        // What's failed or running isn't required then, and the rest can't be told.
        if isKnown, required.unknown == 0 {
            if state == .failing, optional.failed > 0 { return lines }
            if state == .running, let running = running(optional) {
                return lines + [line(.running, running, isOptional: true)]
            }
        }
        let last =
            switch state {
            case .failing: line(.failed, PRText.checks(checks))
            case .running: line(.running, PRText.checks(checks))
            // Only the ones in the list, as one that hasn't started may be missing from it.
            case .passed where isWhole && required.unknown == 0:
                line(.passed, PRText.checks(checks))
            case .passed: line(.unknown, "Not all checks could be read")
            case nil: listed ?? line(.unknown, PRText.checks(checks))
            }
        return skipped == checks.checks.count && skipped > 0 && last.state == .passed
            ? lines : lines + [last]
    }

    // "lint failed", or "lint and unit-tests failed". With more of them their number says more.
    private static func failed(_ checks: HeadChecks, _ need: CheckNeed) -> String? {
        let failed = checks.checks.filter { $0.need == need && $0.isFailed }
        var names: [String] = []
        for name in failed.map({ $0.name(among: failed) }) where !names.contains(name) {
            names.append(name)
        }
        return names.isEmpty || names.count > 2 ? nil : "\(joined(names)) failed"
    }

    private static func running(_ optional: Count) -> String? {
        optional.running == 0 ? nil : "\(count(optional.running, "optional check")) running"
    }

    private static func count(_ count: Int, _ thing: String) -> String {
        "\(count) \(thing)\(count == 1 ? "" : "s")"
    }

    // MARK: - The reviews

    // Nothing while they're on their way.
    private static func changes(
        _ head: PRHead, _ talk: Reading<FullPR>?, _ viewer: String
    ) -> MergeNeed? {
        let none = MergeNeed(.passed, "No changes requested")
        // GitHub wouldn't call it approved with one of those open.
        if head.decision == .approved { return none }
        let isAsked = head.decision == .changesRequested
        // A bot's, or one of somebody who's been asked to look again, only counts once GitHub says
        // it does. Where the line leads goes by the same (ReviewPage.changes).
        let again = Set((talk?.value?.requested ?? []).map { $0.lowercased() })
        let who = people(talk, .changesRequested, viewer) {
            isAsked || !$0.isBot && !again.contains($0.login.lowercased())
        }
        if isAsked || !who.isEmpty {
            return MergeNeed(
                .failed, "Changes requested", who.isEmpty ? nil : "By \(joined(who))",
                about: .changes)
        }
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
            return MergeNeed(
                .passed, "Approved", who.isEmpty ? nil : "By \(joined(who))", about: .approval)
        case .reviewRequired:
            let detail = [
                who.isEmpty ? nil : "\(joined(who)) approved", asked(talk, viewer),
            ].compactMap(\.self).joined(separator: ", ")
            // Only you get a capital, as a name is as GitHub has it.
            let said = detail.hasPrefix("you ") ? "Y" + detail.dropFirst() : detail
            return MergeNeed(
                .approval, "Needs approval", said.isEmpty ? nil : said, about: .approval)
        case .changesRequested: return nil
        case nil:
            return head.isPart
                ? MergeNeed(.unknown, "Approval status unavailable", about: .approval) : nil
        }
    }

    // The people GitHub is waiting for. A part of the answer would leave some of them out.
    private static func asked(_ talk: Reading<FullPR>?, _ viewer: String) -> String? {
        guard case .whole(let pr, _)? = talk, let first = pr.requested.first else { return nil }
        let isYou = { (login: String) in login.lowercased() == viewer.lowercased() }
        let you = pr.requested.contains(where: isYou)
        let one = you ? "you" : first
        return switch pr.requested.count {
        case 1: "\(one) \(you ? "were" : "was") asked"
        case 2: "\(one) and \(pr.requested.first { $0 != one && !isYou($0) } ?? "") were asked"
        case let count: "\(one) and \(count - 1) more were asked"
        }
    }

    // They only stop a merge where the target says so, which GitHub doesn't tell. Without a number
    // when it isn't sure that they're all there.
    private static func open(_ talk: Reading<FullPR>?) -> MergeNeed? {
        guard let talk, let pr = talk.value else { return nil }
        let open = pr.threads.count { !$0.thread.isResolved && !$0.thread.comments.isEmpty }
        guard open > 0 else { return nil }
        if case .whole = talk {
            return MergeNeed(
                .warning, count(open, "open conversation"), about: .conversations,
                isOptional: true)
        }
        return MergeNeed(
            .warning, "Open conversations", about: .conversations, isOptional: true)
    }

    private static func people(
        _ talk: Reading<FullPR>?, _ state: ReviewState, _ viewer: String,
        where counts: (FullPR.Decision) -> Bool = { _ in true }
    ) -> [String] {
        (talk?.value?.decisions ?? []).filter { $0.state == state && counts($0) }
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
    package var wantsChanges = false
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
                return Reviewer(
                    name: name(one.login), says: word,
                    wantsChanges: one.state == .changesRequested, commit: commit)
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
