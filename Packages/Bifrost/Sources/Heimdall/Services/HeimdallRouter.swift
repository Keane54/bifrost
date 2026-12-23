import BifrostFoundation
import BifrostModuleHostCore
import Synchronization

// Answers every call one module makes, checking in the spec's order: the call cap first, so a
// flood of anything costs one cheap check, then that the module is on, that Bifrost knows the
// call, that the user allowed its permission, the args and their caps, that the user chose the
// target the call reads, such as a Slack channel, and the call's own cap. Only then does its
// capability's service run, and the answer goes through the secret filter on the way out. A call
// over a cap is refused with too-fast at once rather than queued.
//
// The router knows no call by name. The policy says what the run may do, the generated ModuleCall
// reads each call and hands it to its capability's service, and the services do the work: the
// core's for a real run, or the samples for a sample run, which hold nothing real to reach.
//
// It's a class rather than a struct as the buckets sit in a Mutex, which can't be copied.
package final class HeimdallRouter: CallRouter {
    private let policy: CallPolicy
    private let services: CapabilityServices
    private let limits: CallLimits
    private let now: @Sendable () -> Duration
    private let buckets: Mutex<[CallBucket: RateBucket]>

    package init(
        policy: CallPolicy, services: CapabilityServices, limits: CallLimits,
        clock: any Clock<Duration>
    ) {
        self.policy = policy
        self.services = services
        self.limits = limits
        now = Timeline(clock).now
        buckets = Mutex(
            Dictionary(uniqueKeysWithValues: CallBucket.allCases.map { ($0, $0.bucket(limits)) }))
    }

    package func answer(name: String, args: WireValue) async -> CallOutcome {
        switch await result(name: name, args: args) {
        case .success(let value): .value(value)
        case .failure(let refusal): refusal.outcome
        }
    }

    private func result(name: String, args: WireValue) async -> Result<WireValue, CallRefusal> {
        guard take(.calls) else { return .failure(.tooFast) }
        guard await policy.isOn() else { return .failure(.moduleOff) }
        guard let needs = ModuleCall.permission(forName: name) else {
            return .failure(.unknownCall)
        }
        if let permission = needs {
            guard await policy.has(permission) else { return .failure(.notAllowed) }
        }
        let call: ModuleCall
        switch ModuleCall.parse(name: name, args: args, limits: limits) {
        case .success(let parsed): call = parsed
        case .failure(let refusal): return .failure(refusal)
        }
        if let target = call.target, !(await policy.hasTarget(target)) {
            return .failure(target.refusal)
        }
        if let bucket = call.bucket, !take(bucket) { return .failure(.tooFast) }
        let answer = await Self.serve(call, policy: policy, services: services)
        // storage.get gives back only what the module stored itself, so it skips the filter,
        // which guards Bifrost's own data and a job's text (user decision, 2026-12-01).
        guard case .success(let value) = answer, call.filtersAnswer else { return answer }
        return .success(SecretFilter.filter(value, secrets: await policy.secrets()))
    }

    // Starts the service in the same main-actor turn as a last isOn check, and makes the module
    // the service sees only here, so a module that went off while its call waited can't start a
    // job or anything else afterwards. A cancelled call stops here too: its run has ended, maybe
    // before its ticket and so isOn have caught up, and the runtime waits for every call task
    // before it finishes.
    @MainActor
    private static func serve(
        _ call: ModuleCall, policy: CallPolicy, services: CapabilityServices
    ) async -> Result<WireValue, CallRefusal> {
        guard !Task.isCancelled, policy.isOn() else { return .failure(.moduleOff) }
        return await call.serve(with: services, module: policy.calling())
    }

    // Takes one from the bucket at the clock's time now. The time is read inside the lock, so
    // the bucket sees its times in the order its calls take from it. Every bucket is there from
    // the start, so the default is never used.
    private func take(_ bucket: CallBucket) -> Bool {
        buckets.withLock { $0[bucket, default: bucket.bucket(limits)].take(1, at: now()) }
    }
}
