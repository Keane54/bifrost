import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// A compiled module built from an older SDK and kept in Fixtures/OldClients exactly as it was
// built, with the commit its SDK came from and the SHA-256 of each built file, which its README
// records too. Each folder holds the build in built and what it was built from in source.
struct OldClient: Sendable, CustomTestStringConvertible {
    let folder: String
    let commit: String
    let codeSha256: String
    let manifestSha256: String
    let sampleSha256: String

    var testDescription: String { folder }

    // A compiled development client built from the v1.7.0 source. Only Bifrost Dev carried the
    // module host at that tag, so it says nothing about modules in the released app.
    static let devClient = OldClient(
        folder: "v1.7.0", commit: "882d2ecddc5afc5ec671e3202628d36cc3006394",
        codeSha256: "aed59b29d5424f38e1e18ecca35c1e85c10ed605fa4c9a9e4714654577154110",
        manifestSha256: "931cac1facf522cf775d9fdc30b3f6960e11b50acae070bede1ff425330c2e7e",
        sampleSha256: "75cccdceee676ca657569cc7282cb91a5cee70f6997ee30055eab40e83d46a92")

    // The unreleased Slack and links SDK at the last commit before the router rewrite.
    static let slackClient = OldClient(
        folder: "eb0222a9", commit: "eb0222a967ad67ac7fee81a9d00c029c4a0f2497",
        codeSha256: "bb7b494d8c3d0bd9de14c88bfc2472e03e51bccd7172cd8f9a1cda0d0f464ecd",
        manifestSha256: "23fa81ca4410932561542e742de39cceec57ed4af3bfbf04b2f53e90082158dc",
        sampleSha256: "a9463cc9df95a11f88eaa62b8fd8e7f6f2fee44c6d0884be7d5c3bdcac8a72be")

    static let all = [devClient, slackClient]

    func folderURL() throws -> URL {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return fixtures.appending(path: "OldClients/\(folder)", directoryHint: .isDirectory)
    }

    func built() throws -> URL {
        try folderURL().appending(path: "built", directoryHint: .isDirectory)
    }
}

// The built module host these tests run the old clients in. The host puts its own sandbox on
// before it reads anything, and macOS won't let a process that's already in a sandbox do that, so
// the host can't start inside the test sandbox (scripts/run-sandboxed.sh) and these tests can't
// run there. scripts/module-host-check/old-clients.sh runs them outside it instead, with
// BIFROST_TEST_MODULE_HOST naming the host. They write no file and start nothing but the host,
// whose self-test has to show reads, writes, sockets, lookups and spawns all refused before
// Bifrost sends it the module, and whose calls only reach the sample services.
enum OldClientHost {
    static let variable = "BIFROST_TEST_MODULE_HOST"
    static let script = "scripts/module-host-check/old-clients.sh"

    static var path: String? {
        guard let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty else {
            return nil
        }
        return path
    }

    // The host to run, or a failed test when there's none to run or the test sandbox is on.
    static func require() throws -> String {
        let path = try #require(path, "\(variable) names no host")
        try #require(
            path.hasPrefix("/") && path.hasSuffix("/bifrost-module-host")
                && FileManager.default.isExecutableFile(atPath: path),
            "\(variable) isn't a built bifrost-module-host: \(path)")
        try #require(
            !TestSandbox.isActive(),
            "The host can't sandbox itself in the test sandbox: use \(script)")
        return path
    }
}

// Heimdall's router with one route cut: that call gets what the router gives a name it doesn't
// know, as if the generated table had lost it, and every other call goes through unchanged.
struct DisconnectedRoute: CallRouter {
    let route: String
    let router: HeimdallRouter

    func answer(name: String, args: WireValue) async -> CallOutcome {
        guard name != route else { return CallRefusal.unknownCall.outcome }
        return await router.answer(name: name, args: args)
    }
}

// What one run of an old client gave: what the module reported for each step, every line of the
// run's log, the lines the sample services logged, the panel as Heimdall's shadow tree holds it,
// and how the run ended once the test stopped it.
struct OldClientRun: Sendable {
    // The start of each of the module's report lines, which the JSON of the report follows.
    static let prefix = "old-client "

    let reports: [String: [String: WireValue]]
    let log: [String]
    let services: [String]
    let panel: [ScreenOp]
    let end: RuntimeEnd?

    // The old client's built folder loaded as Bifrost loads a dev module, and run in sample mode
    // as the hub runs one: the real host, Heimdall's runtime, and the router over the sample
    // policy and the samples from the module's own sample-data.json, which routing can wrap. The
    // panels are open, as they are when someone looks at the module. The run goes until the
    // module reports done or ends by itself, then the test reads the panel and stops it. A manual
    // clock keeps the watchdog and the hello wait still, so a slow runner can't end it early.
    @MainActor
    static func run(
        _ client: OldClient, host: String,
        routing: (HeimdallRouter) -> any CallRouter = { $0 }
    ) async throws -> OldClientRun {
        var dev = try await DevFolder.load(client.built(), limits: .standard).get()
        dev.sampleData = true
        let entry = dev.entry
        let code = try await ModuleFolder.code(of: entry, limits: .standard).get()
        let data = try await DevFolder.sampleData(in: entry.folder, limits: .standard).get()
        let clock = ManualClock()
        let services = Recorder<String>()
        let router = HeimdallRouter(
            policy: .sample(manifest: dev.manifest, data: data, entry: entry, isOn: { true }),
            services: .samples(
                data: data, limits: .standard, clock: clock, log: { services.record($0) }),
            limits: .standard, clock: clock)
        let log = Recorder<String>()
        let runtime = ModuleRuntime(
            manifest: dev.manifest, code: code, hostPath: host,
            environment: HostEnvironment(locale: "en-GB", timeZone: "Europe/London"),
            limits: .standard, relay: ScreenRelay(wake: {}), router: routing(router),
            clock: clock, log: { log.record($0) })
        runtime.setPanels(dev.manifest.panels.map(\.id))
        let ends = Recorder<RuntimeEnd>()
        let ended = TestSignal()
        Task {
            ends.record(await runtime.run())
            ended.send()
        }
        await waitUntil { reports(in: log.values)["done"] != nil || ended.sent }
        let panel = await runtime.attach().snapshot.ops
        await runtime.stop()
        await ended.wait(for: "the end of the old client's run")
        return OldClientRun(
            reports: reports(in: log.values), log: log.values, services: services.values,
            panel: panel, end: ends.values.first)
    }

    // The module's reports by step. A line that isn't one, such as the runtime's own, is left out.
    static func reports(in lines: [String]) -> [String: [String: WireValue]] {
        var found: [String: [String: WireValue]] = [:]
        for line in lines where line.hasPrefix(prefix) {
            let json = Data(line.dropFirst(prefix.count).utf8)
            guard let value = try? JSONDecoder().decode(WireValue.self, from: json),
                case .object(let fields) = value, case .string(let step)? = fields["step"]
            else { continue }
            found[step] = fields
        }
        return found
    }

    // The text nodes of the panel.
    var texts: [String] {
        panel.compactMap { op in
            if case .text(_, let text) = op { text } else { nil }
        }
    }

    // The props of each SourceLink in the panel, in the order the panel draws them.
    var sourceLinks: [WireValue] {
        panel.compactMap { op in
            if case .create(_, .sourceLink, let props) = op { .object(props) } else { nil }
        }
    }

    // MARK: Checks

    // Each check's comment starts with its step in brackets, so a test that cuts one route can
    // tell which checks went red.

    // The run went on until the test stopped it and the module reported every step it got to.
    func checkRan(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(
            end == .stopped && reports["done"] != nil,
            "[run] the run ended \(String(describing: end)) with log \(log)",
            sourceLocation: sourceLocation)
    }

    // What the old client saw at a step, as the JSON gives it. The refusal's message is Bifrost's
    // wording for a person, which a module doesn't branch on, so it's left out. Both sides are
    // compared as compact JSON with sorted keys, so a failure shows the two side by side.
    func check(_ step: String, is json: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let seen = reports[step].map { fields in
            WireValue.object(fields.filter { $0.key != "step" && $0.key != "message" })
        }
        #expect(
            compactJSON(seen) == compactJSON(wire(json)), "[\(step)] what the old client saw",
            sourceLocation: sourceLocation)
    }
}

// A JSON text as a WireValue, so an expectation reads as the JSON the client saw.
func wire(_ json: String, sourceLocation: SourceLocation = #_sourceLocation) -> WireValue? {
    guard let value = try? JSONDecoder().decode(WireValue.self, from: Data(json.utf8)) else {
        Issue.record("The expectation isn't JSON: \(json)", sourceLocation: sourceLocation)
        return nil
    }
    return value
}

// The value as compact JSON with sorted keys, or "nothing".
func compactJSON(_ value: WireValue?) -> String {
    guard let value else { return "nothing" }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
}
