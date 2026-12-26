// The log of one failed job of GitHub Actions as the window shows it (docs/behaviour/
// review-window.md, "Checks") and a CI round gets it: the step that failed, why, and the lines that
// say so. Every secret of a known shape is hidden before anything looks at the text.
import BifrostFoundation
import Foundation

// A job as GitHub tells it: its workflow, how often its run has gone, and its steps.
package struct JobRead: Sendable, Equatable {
    package struct Step: Sendable, Equatable {
        package var number: Int
        package var name: String
        package var failed: Bool

        package init(number: Int, name: String, failed: Bool) {
            self.number = number
            self.name = name
            self.failed = failed
        }
    }

    package var workflow: String?
    // The commit that it tested.
    package var head: CommitID?
    package var steps: [Step]
    // How long it took.
    package var time: TimeInterval?

    package init(
        workflow: String? = nil, head: CommitID? = nil, steps: [Step] = [],
        time: TimeInterval? = nil
    ) {
        self.workflow = workflow
        self.head = head
        self.steps = steps
        self.time = time
    }

    // The first one, as what comes after it can fail because of it.
    var failedStep: Step? { steps.first(where: \.failed) }

    static func decode(_ data: Data) -> JobRead? {
        guard let job = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object else {
            return nil
        }
        func date(_ name: String) -> Date? { PullRequestWire.date(job[name]?.string) }
        let steps = (job["steps"]?.array ?? []).compactMap { step -> Step? in
            guard let step = step.object, case .int(let number)? = step["number"], number > 0,
                let name = step["name"]?.string
            else { return nil }
            let end = step["conclusion"]?.string?.uppercased()
            return Step(
                number: number, name: name,
                failed: end.map(HeadChecks.jobFailures.contains) ?? false)
        }
        var time: TimeInterval?
        if let began = date("started_at"), let ended = date("completed_at"), ended >= began {
            time = ended.timeIntervalSince(began)
        }
        return JobRead(
            workflow: job["workflow_name"]?.string,
            head: job["head_sha"]?.string.flatMap(CommitID.init), steps: steps, time: time)
    }
}

package struct LogText: Sendable, Equatable {
    // How much is up at first, and how much more there is each way with "Show more".
    package static let most = 12
    package static let more = 20
    // What comes before the reason, for what led to it.
    private static let before = 2

    package var lines: [String]
    // How many secrets were in it.
    package var hidden: Int
    package var reason: FailureReason?
    // Another file that the log sends you to for the reason.
    package var pointsTo: String?
    // The lines that are up at first, counted from 0.
    package var shown: Range<Int>

    package init(
        lines: [String], hidden: Int = 0, reason: FailureReason? = nil, pointsTo: String? = nil
    ) {
        self.lines = lines
        self.hidden = hidden
        self.reason = reason
        self.pointsTo = pointsTo
        shown = Self.start(lines, reason)
    }

    // Reads the bytes of a log. files says which paths in it are the repository's.
    static func read(_ data: Data, files: LogFiles) -> LogText {
        let masked = CILog.masked(data)
        var lines = masked.text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(withoutTime)
        while lines.last?.isEmpty == true { lines.removeLast() }
        let found = FailureReason.find(in: lines, files: files)
        return LogText(
            lines: lines, hidden: masked.hidden, reason: found.reason, pointsTo: found.pointsTo)
    }

    // GitHub puts the time before each line: 2026-11-04T09:00:00.1234567Z and a space.
    private static func withoutTime(_ line: Substring) -> String {
        var line = line
        if line.first == "\u{FEFF}" { line.removeFirst() }
        guard let end = line.utf8.prefix(40).firstIndex(of: UInt8(ascii: "Z")),
            line[..<end].utf8.count >= 19, line[..<end].utf8.allSatisfy(isOfTime)
        else { return String(line) }
        let rest = line[line.index(after: end)...]
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    private static func isOfTime(_ unit: UInt8) -> Bool {
        (0x30...0x3A).contains(unit) || [0x2D, 0x2E, 0x54].contains(unit)
    }

    // The reason with what's around it, or else the end. GitHub's own "Process completed with exit
    // code 1" comes after that, and what cleans up can come after it.
    private static func start(_ lines: [String], _ reason: FailureReason?) -> Range<Int> {
        if let reason {
            let first = max(0, min(reason.lines.lowerBound, lines.count) - before)
            var last = min(max(first + most, reason.lines.upperBound), lines.count)
            while last > reason.lines.upperBound, FailureRule.noise.fits(lines[last - 1]) {
                last -= 1
            }
            return first..<max(first, last)
        }
        var end = lines.firstIndex { $0.hasPrefix("##[error]") } ?? lines.count
        while end > 0, FailureRule.noise.fits(lines[end - 1]) { end -= 1 }
        if end == 0 { end = lines.count }
        return max(0, end - most)..<end
    }

    // The lines that are up with this much more of it each way.
    package func shown(more: Int) -> Range<Int> {
        max(0, shown.lowerBound - more)..<min(lines.count, shown.upperBound + more)
    }
}

package struct CheckLog: Sendable, Equatable {
    package enum Body: Sendable, Equatable {
        case text(LogText)
        // GitHub doesn't have it any more.
        case gone
        // The job never got as far as a step.
        case none
    }

    package var job: JobRead
    // The step that failed. nil: no step says so, and the log is the whole job's.
    package var step: String?
    package var body: Body
    // The files of the repository were known, so a path in the log could be told to be one.
    package var knewFiles: Bool

    package init(
        job: JobRead = JobRead(), step: String? = nil, body: Body, knewFiles: Bool = true
    ) {
        self.job = job
        self.step = step
        self.body = body
        self.knewFiles = knewFiles
    }

    package var text: LogText? { if case .text(let text) = body { text } else { nil } }
}
