// The Event log's records in the tests of the rounds.
@testable import BifrostReviews
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport

extension LogWriter {
    // Each record as one line beside the plain lines of the test, and each task that worked.
    static func joining(_ events: Recorder<String>, worked: Recorder<LogTask>? = nil) -> LogWriter {
        LogWriter(record: { events.record($0.line) }, worked: { worked?.record($0) })
    }
}

extension LogRecord {
    // What happened, why, and the line of git, GitHub or Claude Code.
    var line: String {
        [text, why, detail].compactMap { $0 }.joined(separator: " ")
    }
}
