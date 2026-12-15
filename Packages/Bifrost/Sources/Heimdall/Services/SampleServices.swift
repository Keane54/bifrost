import BifrostFoundation
import BifrostModuleHostCore
import Foundation
import Synchronization

// A sample mode run's storage, which only lives in memory: it starts from the sample file's
// values, takes sets and gets for the rest of the run and is gone when the run ends, so the next
// run starts from the file again and nothing reaches the module's real storage. It keeps the real
// storage's cap, measured the same way, so a module that fills its storage here fills it for real
// too.
@MainActor
package final class SampleStorage {
    private let limits: CallLimits
    private var values: [String: WireValue] = [:]
    // The bytes each entry takes in the compact JSON of the values, and their sum.
    private var sizes: [String: Int] = [:]
    private var entryBytes = 0

    package init(_ values: [String: WireValue], limits: CallLimits) {
        self.limits = limits
        for (key, value) in values where value != .null {
            guard let size = ModuleStorage.entrySize(key, value) else { continue }
            self.values[key] = value
            sizes[key] = size
            entryBytes += size
        }
    }

    package func get(_ key: String) -> WireValue {
        values[key] ?? .null
    }

    // As the real storage's set: null removes the key, and a value that would take the values
    // past the cap is refused with storage-full and changes nothing.
    package func set(_ key: String, _ value: WireValue) -> Result<Void, CallRefusal> {
        let old = sizes[key]
        guard value != .null else {
            if let old {
                values[key] = nil
                sizes[key] = nil
                entryBytes -= old
            }
            return .success(())
        }
        guard let size = ModuleStorage.entrySize(key, value) else { return .failure(.badInput) }
        let count = values.count + (old == nil ? 1 : 0)
        guard ModuleStorage.totalBytes(entryBytes - (old ?? 0) + size, count: count)
            <= limits.storageBytes
        else { return .failure(.storageFull) }
        values[key] = value
        sizes[key] = size
        entryBytes += size - (old ?? 0)
        return .success(())
    }
}

// What a dev module's calls reach while Use sample data is on: the answers in its sample file
// and a storage in memory, and nothing else. It holds no link to Bifrost's sessions, usage,
// services, jobs, notifications, Discuss or Slack, so nothing it answers can come from a real
// service, and a notification or a Discuss request only goes to the Event log. A call gets what
// the manifest asks for, whatever the user allowed, as there's no real data here to guard, so an
// author can try every permission without being asked. One the manifest doesn't ask for is still
// refused, as the real router would. The channels the file's slack.channels lists are the ones
// the module counts as having chosen, its Slack reads write no Event log line, and a page was
// never read from Slack, so its fetchedAt is null.
package struct SampleServices: ModuleServices {
    private let manifest: ModuleManifest
    private let data: SampleData
    private let storage: SampleStorage
    private let on: @MainActor @Sendable () -> Bool
    private let log: @Sendable (String) -> Void
    private let discussWait: DiscussWait

    // The clock and limits time the wait between two Discuss requests, as the desk's do.
    package init(
        manifest: ModuleManifest, data: SampleData, storage: SampleStorage,
        limits: CallLimits, clock: any Clock<Duration>,
        isOn: @escaping @MainActor @Sendable () -> Bool,
        log: @escaping @Sendable (String) -> Void
    ) {
        self.manifest = manifest
        self.data = data
        self.storage = storage
        on = isOn
        self.log = log
        discussWait = DiscussWait(timeline: Timeline(clock), wait: limits.discussCooldown)
    }

    @MainActor package func isOn() -> Bool { on() }

    package func has(_ permission: ModulePermission) async -> Bool {
        manifest.permissions.contains { $0.permission == permission }
    }

    @MainActor package func storageGet(_ key: String) async -> WireValue {
        storage.get(key)
    }

    @MainActor package func storageSet(_ key: String, _ value: WireValue) async
        -> Result<Void, CallRefusal>
    {
        storage.set(key, value)
    }

    // The approved Event log texts, after the module's id, which the hub's log puts in front.
    @MainActor package func notify(title: String, body: String) async {
        log("Sample data: a notification, \(title)")
    }

    @MainActor package func sessions() async -> Result<[SessionSummary], CallRefusal> {
        Self.answer(data.sessions)
    }

    @MainActor package func usage() async -> Result<UsageSummary?, CallRefusal> {
        Self.answer(data.usage)
    }

    @MainActor package func serviceStatus() async -> Result<[ServiceSummary], CallRefusal> {
        Self.answer(data.serviceStatus)
    }

    // A job answers at once, with the file's text for a text job and its JSON for a JSON one.
    @MainActor package func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal> {
        if request.json {
            return Self.answer(data.jobJSON).map { .object(["json": $0]) }
        }
        return Self.answer(data.jobText).map { .object(["text": .string($0)]) }
    }

    // The router gives Discuss no rate cap, as the desk holds a module to one request at a time,
    // so each request here waits discussCooldown after the last, as the desk makes a module wait
    // after a cancel. A module that asks in a loop then can't flood the Event log.
    @MainActor package func discuss(_ request: DiscussRequest) async -> Result<Void, CallRefusal> {
        guard discussWait.take() else { return .failure(.discussTooSoon) }
        log("Sample data: a Discuss request, \(request.title)")
        return .success(())
    }

    package func hasChannel(_ id: String) async -> Bool {
        data.slackChannels?.contains { $0.id == id } ?? false
    }

    @MainActor package func slackChannels() async -> Result<WireValue, CallRefusal> {
        Self.answer(data.slackChannels).map { .array($0.map(\.wire)) }
    }

    @MainActor package func slackHistory(_ channel: String, limit: Int) async
        -> Result<WireValue, CallRefusal>
    {
        guard let messages = data.slackHistory?[channel] else { return .failure(.noSampleData) }
        return .success(await Self.page(Array(messages.prefix(limit)), thread: false))
    }

    @MainActor package func slackThread(_ channel: String, ts: String) async
        -> Result<WireValue, CallRefusal>
    {
        let key = SampleData.threadKey(channel: channel, ts: ts)
        guard let messages = data.slackThreads?[key] else { return .failure(.noSampleData) }
        return .success(await Self.page(messages, thread: true))
    }

    @MainActor package func slackUser(_ id: String) async -> Result<WireValue, CallRefusal> {
        Self.answer(data.slackUsers).map { users in
            users[id].map { .object(["id": .string(id), "name": .string($0)]) } ?? .null
        }
    }

    // None of Bifrost's secrets ever reach a sample run, so there's nothing to mask.
    package func secrets() async -> [String] { [] }

    private static func answer<T>(_ answer: T?) -> Result<T, CallRefusal> {
        guard let answer else { return .failure(.noSampleData) }
        return .success(answer)
    }

    // A page fitted to the host's line, measured off the main actor.
    @concurrent
    private static func page(_ messages: [SlackMessage], thread: Bool) async -> WireValue {
        SlackPage(messages: messages, fetchedAt: nil, pending: false).fitted(thread: thread)
    }
}

// When a sample run's last Discuss request went, so the next one waits its turn.
private final class DiscussWait: Sendable {
    private let timeline: Timeline
    private let wait: Duration
    private let last = Mutex<Duration?>(nil)

    init(timeline: Timeline, wait: Duration) {
        self.timeline = timeline
        self.wait = wait
    }

    // True when the wait since the last request is over, which starts it again.
    func take() -> Bool {
        let now = timeline.now()
        return last.withLock { last in
            if let at = last, now - at < wait { return false }
            last = now
            return true
        }
    }
}
