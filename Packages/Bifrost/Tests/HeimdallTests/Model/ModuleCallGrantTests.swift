import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The check ModuleCall.serve makes for every capability: a module that's off or hasn't the
// permission a call needs never reaches the service, and an answer that comes back after either
// went is dropped. The services here answer every call, whatever the module may do, so only that
// check can refuse one, and the calls come from the specs' examples, so a new one is in without
// being added here.

// The module's switches, as Settings has them.
@MainActor
private final class Switches {
    var isOn = true
    var granted = Set(ModulePermission.allCases)

    var module: CallingModule {
        let entry = ModuleEntry(
            manifest: ModuleManifest(
                id: "demo", name: "Demo", framework: 1,
                panels: [ModulePanel(id: "main", title: "Demo")], permissions: []),
            folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
        return CallingModule(
            entry: entry, isOn: { self.isOn }, allows: { self.granted.contains($0) })
    }
}

// One capability's service, which answers every call it gets. It counts the calls, and before each
// answer it lets the main actor go and runs whileWaiting, as the user could change a switch then.
// It writes down each lifecycle event it hears.
@MainActor
private final class Always: StorageCalls, NotifyCalls, BifrostDataCalls, JobsCalls, DiscussCalls,
    SlackCalls, LinksCalls
{
    private(set) var calls = 0
    private(set) var heard: [String] = []
    var whileWaiting: () -> Void = {}

    private func answer<T>(_ value: T) async -> Result<T, CallRefusal> {
        calls += 1
        await Task.yield()
        whileWaiting()
        return .success(value)
    }

    func get(key: String, for module: CallingModule) async -> Result<WireValue, CallRefusal> {
        await answer(.string("kept"))
    }
    func set(key: String, value: WireValue, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    { await answer(()) }
    func notify(title: String, body: String, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    { await answer(()) }
    func sessions(for module: CallingModule) async -> Result<[Session], CallRefusal> {
        await answer([Session(name: "Notes", state: "idle", folder: "/work", branch: nil)])
    }
    func usage(for module: CallingModule) async -> Result<UsageSummary?, CallRefusal> {
        await answer(UsageSummary(source: "account", updatedAt: 1, fiveHour: nil, sevenDay: nil))
    }
    func serviceStatus(for module: CallingModule) async -> Result<[ServiceSummary], CallRefusal> {
        await answer([])
    }
    func job(prompt: String, input: String, json: Bool, for module: CallingModule) async
        -> Result<JobAnswer, CallRefusal>
    { await answer(.jobText(JobText(text: "done"))) }
    func discuss(title: String, cards: [DiscussCard], for module: CallingModule) async
        -> Result<Void, CallRefusal>
    { await answer(()) }
    func channels(for module: CallingModule) async -> Result<[SlackChannel], CallRefusal> {
        await answer([])
    }
    func history(channel: String, limit: Int, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    { await answer(SlackPage(messages: [], fetchedAt: nil, pending: false)) }
    func thread(channel: String, ts: String, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    { await answer(SlackPage(messages: [], fetchedAt: nil, pending: false)) }
    func user(id: String, for module: CallingModule) async -> Result<SlackUser?, CallRefusal> {
        await answer(SlackUser(id: id, name: "user-a"))
    }

    func runEnded(module: String) { heard.append("ended") }
    func revoked(_ permission: ModulePermission, module: String) { heard.append("revoked") }
    func forget(module: String) async { heard.append("forgotten") }
    func stopAll() { heard.append("stopped") }
    func flush() async { heard.append("flushed") }
}

// The calls that answer with nothing, whatever happens.
private let silent: Set<String> = ["storage.set", "notify", "discuss.request"]

@MainActor
@Suite("Module call grants")
struct ModuleCallGrantTests {
    private func services(_ one: Always) -> CapabilityServices {
        CapabilityServices(
            storage: one, notify: one, bifrostData: one, jobs: one, discuss: one, slack: one,
            links: one)
    }

    // Every call the generated code has, each with the args of an example that answers.
    private func calls() throws -> [(name: String, call: ModuleCall)] {
        let names = HostInventory.current.capabilities.values.flatMap(\.calls.keys).sorted()
        #expect(names.count >= 12)
        return try names.map { name in
            let example = try #require(
                CapabilityExamples.all.first {
                    if case .answer = $0.outcome { $0.call == name } else { false }
                }, "\(name) has no example that answers")
            return (
                name,
                try ModuleCall.parse(name: name, args: example.args, limits: .standard).get()
            )
        }
    }

    @Test func everyCallWithAPermissionIsRefusedWithoutIt() async throws {
        var needing = 0
        for (name, call) in try calls() {
            let one = Always()
            let switches = Switches()
            expectEqual(ModuleCall.permission(forName: name), .some(call.permission), "\(name)")
            if let permission = call.permission {
                needing += 1
                switches.granted.remove(permission)
                let refused = await call.serve(with: services(one), module: switches.module)
                expectEqual(refused, .failure(.notAllowed), "\(name)")
            } else {
                switches.granted = []
                let answer = await call.serve(with: services(one), module: switches.module)
                #expect((try? answer.get()) != nil, "\(name)")
            }
            expectEqual(one.calls, (call.permission == nil ? 1 : 0), "\(name)")

            switches.granted = Set(ModulePermission.allCases)
            switches.isOn = false
            let off = await call.serve(with: services(one), module: switches.module)
            expectEqual(off, .failure(.moduleOff), "\(name)")
            expectEqual(one.calls, (call.permission == nil ? 1 : 0), "\(name)")
        }
        #expect(needing >= 10)
    }

    // A call that needed no permission keeps its answer, and so does one whose answer is nothing,
    // as what it did is done.
    @Test func aGrantLostWhileACallWaitsLosesTheAnswer() async throws {
        for (name, call) in try calls() {
            for goesOff in [false, true] {
                let one = Always()
                let switches = Switches()
                one.whileWaiting = {
                    if goesOff { switches.isOn = false } else { switches.granted = [] }
                }
                let answer = await call.serve(with: services(one), module: switches.module)
                expectEqual(one.calls, 1, "\(name)")
                if silent.contains(name) {
                    expectEqual(answer, .success(.null), "\(name)")
                } else if call.permission == nil {
                    expectEqual(answer, .success(.string("kept")), "\(name)")
                } else {
                    expectEqual(answer, .failure(goesOff ? .moduleOff : .notAllowed), "\(name)")
                }
            }
        }
    }

    // all has one service for each capability core.json lists that has calls or permissions, in its
    // order, so walking it tells every one of them.
    @Test func everyServiceHearsEachLifecycleEvent() async throws {
        let each = (0..<7).map { _ in Always() }
        let services = CapabilityServices(
            storage: each[0], notify: each[1], bifrostData: each[2], jobs: each[3],
            discuss: each[4], slack: each[5], links: each[6])
        expectEqual(services.all.map(ObjectIdentifier.init), each.map(ObjectIdentifier.init))
        expectEqual(Mirror(reflecting: services).children.count, each.count)

        let file = try Repo.root().appending(path: "modules/protocol/core.json")
        let core = try JSONDecoder().decode(CoreList.self, from: Data(contentsOf: file))
        let served = core.capabilities.filter { $0 != "ui" }
        let fields = Mirror(reflecting: services).children.compactMap(\.label)
        expectEqual(fields, served.map(camel))

        for service in services.all {
            service.runEnded(module: "demo")
            service.revoked(.notify, module: "demo")
            await service.forget(module: "demo")
            service.stopAll()
            await service.flush()
        }
        for one in each {
            expectEqual(one.heard, ["ended", "revoked", "forgotten", "stopped", "flushed"])
        }
    }

    private struct CoreList: Decodable { let capabilities: [String] }

    private func camel(_ name: String) -> String {
        let parts = name.split(separator: "-")
        return ([String(parts[0])] + parts.dropFirst().map(\.capitalized)).joined()
    }
}
