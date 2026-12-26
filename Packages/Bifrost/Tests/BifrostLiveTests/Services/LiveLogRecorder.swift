import BifrostFoundation
import BifrostLive
import Synchronization

// A Live details log that records each event and what went well, each in their order.
final class LiveLogRecorder: LiveLog {
    private let recorded = Mutex<[LiveLogEvent]>([])

    private let worked = Mutex<[LogTask]>([])

    var events: [LiveLogEvent] { recorded.withLock { $0 } }
    var work: [LogTask] { worked.withLock { $0 } }

    func record(_ event: LiveLogEvent) { recorded.withLock { $0.append(event) } }
    func worked(_ task: LogTask) { worked.withLock { $0.append(task) } }
}
