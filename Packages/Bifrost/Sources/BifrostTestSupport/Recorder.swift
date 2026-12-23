import BifrostFoundation
import BifrostReviews
import BifrostSessions
import Observation
import Synchronization

// The values that a test records, in their order: the events of a log, the calls of a callback,
// or the values of an observation. A value can come from any thread.
package final class Recorder<Value: Sendable>: Sendable {
    private let recorded = Mutex<[Value]>([])
    private let follow = Mutex<Task<Void, Never>?>(nil)

    package init() {}

    // Record the values of an observation, as the shell follows the services: the value of now,
    // then the value after each change. stop() or the end of the recorder ends the observation.
    @MainActor
    package convenience init(following changes: Observations<Value, Never>) {
        self.init()
        let task = Task { [weak self] in
            for await value in changes { self?.record(value) }
        }
        follow.withLock { $0 = task }
    }

    deinit { stop() }

    package func record(_ value: Value) { recorded.withLock { $0.append(value) } }

    package var values: [Value] { recorded.withLock { $0 } }

    // End the observation that the recorder follows.
    package func stop() { follow.withLock { $0?.cancel() } }
}

extension LogWriter {
    // The Event log of a test that only looks at what went wrong: each record as one line, with
    // its reason and its detail.
    package static func lines(_ recorder: Recorder<String>) -> LogWriter {
        LogWriter(
            record: { record in
                recorder.record(
                    [record.text, record.why, record.detail].compactMap { $0 }
                        .joined(separator: " "))
            }, worked: { _ in })
    }

    // The same with only what a record says about the reason: why, else its detail, else its text.
    package static func reasons(_ recorder: Recorder<String>) -> LogWriter {
        LogWriter(
            record: { recorder.record($0.why ?? $0.detail ?? $0.text) }, worked: { _ in })
    }
}

// An Event log for the test of a part that writes to it, without the panel's model.
@MainActor
package final class TestLog {
    package private(set) var log = EventLog()

    package init() {}

    // What a part writes down, and in the order of the log: the records, and the ones that are
    // still wrong.
    package var records: [LogRecord] { log.entries.compactMap(\.record) }
    package var problems: [LogRecord] {
        log.entries.filter { $0.run?.worked == nil }.compactMap(\.record)
    }

    // A log that has a failure of each task from before, for a test of what closes it.
    package convenience init(wrong tasks: LogTask...) {
        self.init()
        for task in tasks { writer.record(LogRecord(task, fault: nil, "It failed before.")) }
    }

    package var writer: LogWriter {
        LogWriter(
            record: { [self] in _ = log.record($0, at: 1) },
            worked: { [self] in _ = log.worked($0, at: 2) })
    }
}

// The log of a store in a test.
extension Recorder: StoreLog where Value == StoreEvent {}

// The log of the sessions in a test.
extension Recorder: SessionsLog where Value == SessionsLogEvent {}

// The log of the account usage poller in a test.
extension Recorder: AccountUsageLog where Value == AccountUsageEvent {}

// The log of a notifier in a test.
extension Recorder: NotifierLog where Value == NotifierEvent {}

// The log of the integration (the settings edit and the old hook data) in a test.
extension Recorder: IntegrationLog where Value == IntegrationLogEvent {}

// The log of the Reviews watcher in a test.
extension Recorder: ReviewsLog where Value == ReviewsLogEvent {}
