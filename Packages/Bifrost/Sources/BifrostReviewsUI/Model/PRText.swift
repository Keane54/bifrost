// What Overview and Checks say about the open pull request, as plain values
// (docs/behaviour/review-window.md, "Overview" and "Checks").
import BifrostReviews
import Foundation

package enum PRText {
    // A template's hints to whoever fills it in aren't for the reader. This takes them out of code
    // too, so it's for a line about a text and never for the text itself.
    package static func body(_ text: String) -> String {
        var (shown, rest) = ("", text[...])
        // A pattern for this takes minutes on a text that only opens them.
        while let start = rest.range(of: "<!--"),
            let end = rest[start.upperBound...].range(of: "-->")
        {
            shown += rest[..<start.lowerBound]
            rest = rest[end.upperBound...]
        }
        return (shown + rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // The first paragraph of a description, without the headings over it. nil when it doesn't start
    // with one, but with a list or a table for example.
    package static func lead(_ body: String) -> String? {
        for block in body.replacing("\r\n", with: "\n").split(separator: "\n\n") {
            let lines = block.split(separator: "\n").drop { isHeading($0) }
            guard let first = lines.first else { continue }
            return first.starts(with: /\s*([-*+>|<]|```|!\[|\d+[.)])/)
                && !first.starts(with: "**") ? nil : lines.joined(separator: "\n")
        }
        return nil
    }

    // "## Why", or a line that's all bold.
    private static func isHeading(_ line: Substring) -> Bool {
        line.starts(with: /\s*#{1,6}\s/) || line.wholeMatch(of: /\s*\*\*[^*]+\*\*:?\s*/) != nil
    }

    // MARK: - The conversations

    // One conversation, on a line or in general. A review with a text of its own is one too.
    package struct Talk: Sendable, Equatable, Identifiable {
        package struct Said: Sendable, Equatable, Identifiable {
            package var id: String
            package var author: String
            package var at: Date
            // Without the hints of a template, for a line about it.
            package var text: String
            // As it was typed, for Prose, which knows a hint from code that looks like one.
            package var typed: String
            package var isBot: Bool

            package init(
                id: String, author: String, at: Date, typed: String, isBot: Bool = false
            ) {
                self.id = id
                self.author = author
                self.at = at
                self.typed = typed
                self.isBot = isBot
                text = PRText.body(typed)
            }
        }

        package var id: String
        // The conversation of GitHub's it is, which can be answered. A comment in general can't.
        package var conversation: NodeID?
        // "FilesPage.swift:12", with the whole path apart.
        package var place: String?
        package var path: String?
        package var isOutdated = false
        package var isResolved = false
        // There's more of it on GitHub.
        package var isPart = false
        package var said: [Said]

        // The last thing a person said, or what a bot did when nobody has.
        var lastByPerson: Said? { said.last { !$0.isBot } ?? said.last }
    }

    // "PD" for payments-dev, "JO" for joanne.
    package static func initials(_ login: String) -> String {
        let parts = login.split { !$0.isLetter && !$0.isNumber }
        let letters = parts.count > 1 ? String(parts.prefix(2).compactMap(\.first)) : login
        return String(letters.prefix(2)).uppercased()
    }

    package static func talk(_ full: FullThread) -> Talk {
        let thread = full.thread
        let name = thread.path.split(separator: "/").last.map(String.init) ?? thread.path
        // One on the whole file has no line either, and isn't outdated for that.
        let place =
            full.isOutdated
            ? "\(name), outdated" : thread.line.map { "\(name):\($0)" } ?? name
        return Talk(
            id: thread.id.text, conversation: thread.id, place: place, path: thread.path,
            isOutdated: full.isOutdated, isResolved: thread.isResolved, isPart: thread.commentsCut,
            said: thread.comments.map(said))
    }

    static func said(_ comment: PRComment) -> Talk.Said {
        Talk.Said(
            id: comment.id.text, author: comment.author.login, at: comment.createdAt,
            typed: comment.body, isBot: comment.author.isBot)
    }

    // The text of a review, or nil for one that isn't submitted.
    static func said(_ review: PRReview) -> Talk.Said? {
        review.submittedAt.map {
            Talk.Said(
                id: review.id.text, author: review.author.login, at: $0, typed: review.body,
                isBot: review.author.isBot)
        }
    }

    // From the oldest to the newest, so it reads as it happened.
    package static func talks(_ pr: FullPR) -> [Talk] {
        let threads = pr.threads.filter { !$0.thread.comments.isEmpty }.map(talk)
        let comments = pr.comments.map { Talk(id: $0.id.text, said: [said($0)]) }
        let reviews = pr.reviews.compactMap { review -> Talk? in
            guard review.state != .pending, let at = review.submittedAt, !body(review.body).isEmpty
            else { return nil }
            return Talk(
                id: review.id.text,
                said: [
                    Talk.Said(
                        id: review.id.text, author: review.author.login, at: at,
                        typed: review.body)
                ])
        }
        return (threads + comments + reviews).sorted {
            ($0.said.first?.at ?? .distantPast, $0.id) < ($1.said.first?.at ?? .distantPast, $1.id)
        }
    }

    // MARK: - The checks

    // By the rule of the list, so one that failed counts while others still run. The verdict is for
    // a round, which waits until they're all done, and only says here why there's no result.
    package static func checks(_ checks: HeadChecks) -> String {
        switch CIState(checks) {
        // The skipped ones have a line of their own where they're listed.
        case .passed: counted(checks, "passed") { $0.outcome == .passed && !$0.isSkipped }
        case .failing: counted(checks, "failed") { $0.isFailed }
        case .running: counted(checks, "running") { $0.outcome == .running }
        case nil: checks.verdict == .noChecks ? "No checks" : "Check status unavailable"
        }
    }

    // "3 checks failed". Without a number when the list is only a part, is of another commit, or
    // has none that says so, as when only the test merge failed.
    private static func counted(
        _ checks: HeadChecks, _ word: String, _ isOne: (HeadCheck) -> Bool
    ) -> String {
        let count = checks.checks.count(where: isOne)
        guard checks.onHead, !checks.cut, count > 0 else { return "Checks \(word)" }
        return "\(count) check\(count == 1 ? "" : "s") \(word)"
    }

    package static func outcome(_ check: HeadCheck) -> String {
        switch check.outcome {
        case .running: "Running"
        case .passed:
            switch check.passedAs {
            case .skipped: "Skipped"
            case .neutral: "Neutral"
            case nil: "Passed"
            }
        case .other: "Unknown"
        case .failed(let how):
            switch how {
            case "TIMED_OUT": "Timed out"
            case "CANCELLED": "Cancelled"
            case "STARTUP_FAILURE": "Didn\u{2019}t start"
            case "ACTION_REQUIRED": "Needs an action"
            default: "Failed"
            }
        }
    }

    // The ones that need you first, each group by name. A failed one that has to pass comes before
    // one that doesn't.
    package static func sorted(_ checks: [HeadCheck]) -> [HeadCheck] {
        func place(_ check: HeadCheck) -> Int {
            switch check.outcome {
            case .failed: check.need == .notRequired ? 1 : 0
            case .running: 2
            case .other: 3
            case .passed: 4
            }
        }
        return checks.enumerated().sorted { left, right in
            let (one, two) = (place(left.element), place(right.element))
            if one != two { return one < two }
            let names = left.element.name.localizedStandardCompare(right.element.name)
            return names == .orderedSame ? left.offset < right.offset : names == .orderedAscending
        }.map(\.element)
    }
}
