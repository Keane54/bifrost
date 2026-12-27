// What Checks says about a check, as plain text (docs/behaviour/review-window.md, "Checks").
import BifrostFoundation
import BifrostReviews
import Foundation

extension HeadCheck {
    // The two rows that open to show what's in them. nil: it has a row of its own.
    enum Folded: CaseIterable { case passed, skipped }

    var folded: Folded? {
        outcome == .passed ? (passedAs == nil ? .passed : .skipped) : nil
    }

    // It's in nobody's way, although it failed.
    fileprivate var isOptional: Bool { isFailed && need == .notRequired }
}

enum CheckText {
    static func icon(_ check: HeadCheck) -> MergeNeed.State {
        switch check.outcome {
        case .failed: check.isOptional ? .warning : .failed
        case .running: .running
        case .other: .unknown
        case .passed: check.folded == .passed ? .passed : .skipped
        }
    }

    // "Optional, 1m 12s" or "Timed out, optional". Its icon says that it failed.
    static func summary(_ check: HeadCheck, _ log: CheckLog?) -> String {
        let outcome = PRText.outcome(check) == "Failed" ? nil : PRText.outcome(check)
        let need = check.isOptional ? (outcome == nil ? "Optional" : "optional") : nil
        return [outcome, need, log?.job.time.map(time)].compactMap(\.self)
            .joined(separator: ", ")
    }

    // All of it, for the tip: "unit tests \u{00B7} optional \u{00B7} 1m 12s". With a step, that it
    // failed goes without saying.
    static func facts(_ check: HeadCheck, _ log: CheckLog?) -> String {
        let outcome = PRText.outcome(check)
        let need: String? =
            switch check.need {
            case .required: "required"
            case .notRequired: "optional"
            case .notKnown: nil
            }
        let step = log?.step
        return [
            step, step == nil || outcome != "Failed" ? outcome : nil, need,
            log?.job.time.map(time),
        ].compactMap(\.self).joined(separator: " \u{00B7} ")
    }

    // Where a click takes you, as not every check is GitHub's own.
    static func leads(_ check: HeadCheck) -> String? {
        guard let host = check.url?.host() else { return nil }
        return "Open on \(host == "github.com" ? "GitHub" : withoutHiddenCharacters(host))"
    }

    // The heading only counts the ones that failed.
    static func alsoRunning(_ checks: HeadChecks) -> String? {
        guard checks.onHead, checks.checks.contains(where: \.isFailed) else { return nil }
        let running = checks.checks.count { $0.outcome == .running }
        return running > 0 ? "\(running) running" : nil
    }

    // The row the others are folded under, such as "9 passed".
    static func folded(_ checks: [HeadCheck]) -> String {
        let words = Set(checks.map { PRText.outcome($0).lowercased() })
        return "\(checks.count) \(words.sorted().reversed().joined(separator: " or "))"
    }

    static func time(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds / 60 % 60)m"
    }

    // "Lines 21-32 of 37" or "Line 1 of 1", and how many secrets Bifrost took out.
    static func lines(_ shown: Range<Int>, _ text: LogText) -> String {
        let which =
            shown.count == 1
            ? "Line \(shown.upperBound)" : "Lines \(shown.lowerBound + 1)-\(shown.upperBound)"
        let all = "\(which) of \(text.lines.count)"
        switch text.hidden {
        case 0: return all
        case 1: return all + ", 1 secret hidden"
        default: return all + ", \(text.hidden) secrets hidden"
        }
    }
}
