import BifrostFoundation
import BifrostModuleHostCore
import Synchronization

// What one module's calls can reach, bound to that module, so a call can never name another.
//
// isOn is true while the module is listed, Developer mode is on and the run the router was made
// for is still the module's current one. The router asks it again, on the main actor, in the
// same turn as it starts each service, which is why those are main-actor too. So a call that was
// already in flight when the module's last panel closed, and its jobs were cancelled, finds the
// module off and starts nothing. A service has to start its work before its first await to keep
// that promise.
//
// The three reads can refuse, which only sample data does, when its file has no answer for one.
// hasChannel says whether the user chose the Slack channel for the module, and each Slack call
// gives its answer in the shape the module gets it, or its refusal.
//
// A capability that's moved onto its generated calls hands the router its service instead, and
// calling gives the module as that service sees it, which the router asks for in the same turn
// as it serves the call.
package protocol ModuleServices: Sendable {
    @MainActor func isOn() -> Bool
    func has(_ permission: ModulePermission) async -> Bool
    func hasChannel(_ id: String) async -> Bool
    @MainActor func calling() -> CallingModule
    @MainActor var storage: any StorageCalls { get }
    @MainActor func notify(title: String, body: String) async
    @MainActor func sessions() async -> Result<[SessionSummary], CallRefusal>
    @MainActor func usage() async -> Result<UsageSummary?, CallRefusal>
    @MainActor func serviceStatus() async -> Result<[ServiceSummary], CallRefusal>
    @MainActor func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal>
    @MainActor func discuss(_ request: DiscussRequest) async -> Result<Void, CallRefusal>
    @MainActor func slackChannels() async -> Result<WireValue, CallRefusal>
    @MainActor func slackHistory(_ channel: String, limit: Int) async
        -> Result<WireValue, CallRefusal>
    @MainActor func slackThread(_ channel: String, ts: String) async
        -> Result<WireValue, CallRefusal>
    @MainActor func slackUser(_ id: String) async -> Result<WireValue, CallRefusal>
    func secrets() async -> [String]
}

// Answers every call one module makes, checking in the spec's order: the call cap first, so a
// flood of anything costs one cheap check, then that the module is on, that Bifrost knows the
// call, that the user allowed its permission, the args and their caps, that the user chose the
// Slack channel the call reads, and the set or notification cap. Only then does the service run,
// and its answer goes through the secret filter on the way out. A call over a cap is refused with
// too-fast at once rather than queued.
//
// It's a class rather than a struct as the buckets sit in a Mutex, which can't be copied.
package final class HeimdallRouter: CallRouter {
    private struct Buckets {
        var calls: RateBucket
        var sets: RateBucket
        var notifications: RateBucket
    }

    private let services: any ModuleServices
    private let limits: CallLimits
    private let now: @Sendable () -> Duration
    private let buckets: Mutex<Buckets>

    package init(services: any ModuleServices, limits: CallLimits, clock: any Clock<Duration>) {
        self.services = services
        self.limits = limits
        now = Timeline(clock).now
        buckets = Mutex(
            Buckets(
                calls: RateBucket(burst: limits.callBurst, perSecond: limits.callsPerSecond),
                sets: RateBucket(burst: limits.setBurst, perSecond: limits.setsPerSecond),
                notifications: RateBucket(
                    burst: limits.notifyBurst, refillEvery: limits.notifyRefill)))
    }

    package func answer(name: String, args: WireValue) async -> CallOutcome {
        switch await result(name: name, args: args) {
        case .success(let value): .value(value)
        case .failure(let refusal): refusal.outcome
        }
    }

    private func result(name: String, args: WireValue) async -> Result<WireValue, CallRefusal> {
        guard take(\.calls) else { return .failure(.tooFast) }
        guard await services.isOn() else { return .failure(.moduleOff) }
        guard let needs = ModuleCall.permission(forName: name) else {
            return .failure(.unknownCall)
        }
        if let permission = needs {
            guard await services.has(permission) else { return .failure(.notAllowed) }
        }
        let call: ModuleCall
        switch ModuleCall.parse(name: name, args: args, limits: limits) {
        case .success(let parsed): call = parsed
        case .failure(let refusal): return .failure(refusal)
        }
        if let channel = call.channel, !(await services.hasChannel(channel)) {
            return .failure(.channelNotChosen)
        }
        if let bucket = Self.bucket(for: call), !take(bucket) { return .failure(.tooFast) }
        let answer = await Self.serve(call, with: services)
        guard case .success(let value) = answer else { return answer }
        // storage.get gives back only what the module stored itself, so it skips the filter,
        // which guards Bifrost's own data and a job's text (user decision, 2026-12-01).
        if case .storage(let storage) = call, !storage.filtersAnswer { return answer }
        return .success(SecretFilter.filter(value, secrets: await services.secrets()))
    }

    // Starts the service in the same main-actor turn as a last isOn check, so a module that went
    // off while its call waited can't start a job or anything else afterwards. A cancelled call
    // stops here too: its run has ended, maybe before its ticket and so isOn have caught up, and
    // the runtime waits for every call task before it finishes.
    @MainActor
    private static func serve(_ call: ModuleCall, with services: any ModuleServices) async
        -> Result<WireValue, CallRefusal>
    {
        guard !Task.isCancelled, services.isOn() else { return .failure(.moduleOff) }
        switch call {
        case .storage(let call):
            return await call.serve(with: services.storage, for: services.calling())
        case .notify(let title, let body):
            await services.notify(title: title, body: body)
            return .success(.null)
        case .sessionsList:
            switch await services.sessions() {
            case .success(let sessions): return .success(await sessionList(sessions))
            case .failure(let refusal): return .failure(refusal)
            }
        case .usageGet:
            return await services.usage().map { $0?.wire ?? .null }
        case .serviceStatusGet:
            return await services.serviceStatus().map { .array($0.map(\.wire)) }
        case .job(let request):
            return await services.job(request)
        case .discuss(let request):
            return await services.discuss(request).map { WireValue.null }
        case .slackChannels:
            return await services.slackChannels()
        case .slackHistory(let channel, let limit):
            return await services.slackHistory(channel, limit: limit)
        case .slackThread(let channel, let ts):
            return await services.slackThread(channel, ts: ts)
        case .slackUser(let id):
            return await services.slackUser(id)
        }
    }

    // The list measures each row as it goes, so it's built off the main actor, as a module can
    // ask for it up to callsPerSecond times a second.
    @concurrent
    private static func sessionList(_ sessions: [SessionSummary]) async -> WireValue {
        SessionSummary.list(sessions)
    }

    // Storage sets and notifications each have a cap of their own on top of the call cap. Slack's
    // reads don't need one, as the reader holds each module to its own queue on Slack's budget.
    private static func bucket(for call: ModuleCall) -> WritableKeyPath<Buckets, RateBucket>? {
        switch call {
        case .storage(let call): call.bucket.map(path)
        case .notify: \.notifications
        case .sessionsList, .usageGet, .serviceStatusGet, .job, .discuss,
            .slackChannels, .slackHistory, .slackThread, .slackUser:
            nil
        }
    }

    // The router's own bucket for a call's generated one, as it keeps its buckets by name.
    private static func path(_ bucket: CallBucket) -> WritableKeyPath<Buckets, RateBucket> {
        switch bucket {
        case .calls: \.calls
        case .sets: \.sets
        case .notifications: \.notifications
        }
    }

    // Takes one from the bucket at the clock's time now. The time is read inside the lock, so
    // the bucket sees its times in the order its calls take from it.
    private func take(_ bucket: WritableKeyPath<Buckets, RateBucket>) -> Bool {
        buckets.withLock { $0[keyPath: bucket].take(1, at: now()) }
    }
}
