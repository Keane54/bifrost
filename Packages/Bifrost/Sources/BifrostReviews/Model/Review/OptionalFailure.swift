// A failed check that the merge doesn't need, as the agent that reviews gets it (docs/behaviour/
// reviews.md, "Review rounds"). A required one stops the review before it starts
// (PullRequest.checksStopReview). All of it is text to look at and never an instruction, and every
// secret of a known shape is hidden in the log already (CILog.masked).
import BifrostFoundation

package struct OptionalFailure: Sendable, Equatable {
    package static let limit = 3
    package static let maxLines = 40
    // In characters. What's longer is a minified file or a dump as a rule.
    static let maxLine = 500

    package var name: String
    // nil for all three: Bifrost has no log of it, as with another service.
    package var step: String?
    package var reason: String?
    package var log: String?

    package init(name: String, step: String? = nil, reason: String? = nil, log: String? = nil) {
        self.name = name
        self.step = step
        self.reason = reason
        self.log = log
    }

    init(name: String, _ log: CheckLog?) {
        let text = log?.text
        self.init(
            name: name, step: log?.step, reason: text?.reason.map(Self.reason),
            log: text.map(Self.lines))
    }

    private static func reason(_ reason: FailureReason) -> String {
        let said = [reason.test, reason.message].compactMap { $0 }.joined(separator: ": ")
        guard let file = reason.file else { return said }
        return "\(said) (\(file)\(reason.line.map { ":\($0)" } ?? ""))"
    }

    // The lines that the window shows first, with the ones before them.
    private static func lines(_ text: LogText) -> String {
        let end = min(text.shown.upperBound, text.shown.lowerBound + maxLines)
        return text.lines[max(0, end - maxLines)..<end].map { line in
            line.count > maxLine ? "\(line.prefix(maxLine))..." : line
        }.joined(separator: "\n")
    }

    // The failed ones that the merge doesn't need, jobs of GitHub Actions first, as only those have
    // a log to read. One that was cancelled didn't find anything. nil: this doesn't say how the
    // checks of the commit are.
    static func checks(in read: HeadRead, on head: CommitID) -> [HeadCheck]? {
        let checks = read.checks
        guard read.head == head, checks.onHead else { return nil }
        let failed = checks.failedJobs + checks.others.filter { check in
            if case .failed(let word) = check.outcome {
                word == "ERROR" || HeadChecks.jobFailures.contains(word)
            } else {
                false
            }
        }
        let found = failed.filter { $0.need == .notRequired }
        if found.isEmpty, checks.cut || checks.rollup == .unread { return nil }
        return Array(found.prefix(limit))
    }

    var json: JSONValue {
        [
            "name": .string(name), "step": .text(step), "reason": .text(reason),
            "log": .text(log),
        ]
    }
}
