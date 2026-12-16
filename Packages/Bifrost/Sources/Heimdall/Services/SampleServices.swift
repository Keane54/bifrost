import BifrostFoundation
import BifrostModuleHostCore
import Foundation
import Synchronization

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
    private let storage: StorageSamples
    private let notifications: NotifySamples
    private let bifrostData: BifrostDataSamples
    private let jobs: JobsSamples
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
        self.storage = StorageSamples(storage)
        notifications = NotifySamples(log: log)
        bifrostData = BifrostDataSamples(
            sessions: data.sessions?.map(\.answer), usage: data.usage,
            serviceStatus: data.serviceStatus)
        jobs = JobsSamples(text: data.jobText, json: data.jobJSON)
        on = isOn
        self.log = log
        discussWait = DiscussWait(timeline: Timeline(clock), wait: limits.discussCooldown)
    }

    @MainActor package func isOn() -> Bool { on() }

    package func has(_ permission: ModulePermission) async -> Bool {
        manifest.permissions.contains { $0.permission == permission }
    }

    // Storage goes through its generated glue to the run's storage in memory, and a get that
    // could fail answers null, as ModuleServices has it.
    @MainActor package func storageGet(_ key: String) async -> WireValue {
        let answer = await StorageCall.get(key: key).serve(with: storage, for: calling())
        guard case .success(let value) = answer else { return .null }
        return value
    }

    @MainActor package func storageSet(_ key: String, _ value: WireValue) async
        -> Result<Void, CallRefusal>
    {
        await StorageCall.set(key: key, value: value).serve(with: storage, for: calling())
            .map { _ in () }
    }

    // A notification goes through its generated glue to its sample, which only logs it.
    @MainActor package func notify(title: String, body: String) async {
        _ = await NotifyCall.notify(title: title, body: body)
            .serve(with: notifications, for: calling())
    }

    // The data calls answer the file's values through their generated samples. The router still
    // orders and cuts the session list itself until bifrost-data's step 8 part, so sessions hands
    // it the file's rows, whose ids and times keep the file's order.
    @MainActor package func sessions() async -> Result<[SessionSummary], CallRefusal> {
        Self.answer(data.sessions)
    }

    @MainActor package func usage() async -> Result<UsageSummary?, CallRefusal> {
        await bifrostData.usage(for: calling())
    }

    @MainActor package func serviceStatus() async -> Result<[ServiceSummary], CallRefusal> {
        await bifrostData.serviceStatus(for: calling())
    }

    // A job goes through its generated glue to its sample, which answers at once with the file's
    // text for a text job and its JSON for a JSON one.
    @MainActor package func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal> {
        await JobsCall.job(prompt: request.prompt, input: request.input, json: request.json)
            .serve(with: jobs, for: calling())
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

    // The module as a sample's answer sees it. A sample run is always a dev module's, and no
    // sample reads its folder or hashes, so the entry carries only the manifest. It allows what
    // the manifest asks for while the run's on, as a sample run's calls get.
    @MainActor private func calling() -> CallingModule {
        let entry = ModuleEntry(
            manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev,
            sampleData: true)
        return CallingModule(
            entry: entry, isOn: { on() },
            allows: { permission in
                on() && manifest.permissions.contains { $0.permission == permission }
            })
    }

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
