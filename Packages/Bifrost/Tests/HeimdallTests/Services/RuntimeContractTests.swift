import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The module runtime's contract, proved through the real host. Fixtures/RuntimeContract/probe.js
// runs as a module in the built bifrost-module-host, as Bifrost runs one, so it gets the host's
// own JavaScriptCore options, context and globals, and contract.json says what it has to find:
// every global and method the module config declares is there, every probe and every one of the
// host's globals is there and behaves, every API the minimum macOS lacks is there exactly when the
// Mac running the test is at or past the macOS that brings it, and behaves when it is, and every
// API the table says a module never has is missing. node modules/framework/test/runtime-contract.ts
// makes both files from module-runtime.ts, the module config and runtime-probes.ts, and a test
// there holds them to those, so this can't fall behind the table.
//
// What a module never has is missing for one of two reasons, which contract.json gives for each.
// What the host itself keeps away, such as shared memory, WebAssembly, Node's and the web's
// globals and the console methods it leaves out, has to be missing on every macOS. What
// JavaScriptCore keeps behind a feature flag, which is explicit resource management, Temporal and
// ShadowRealm, has to be missing on every release of the minimum's major version, macOS 26, as a
// point release that turned one on would break modules on the Macs that have it. A later major
// version is expected to turn some on, explicit resource management most likely in a macOS 27
// release, so there the test reports each one it finds as a known issue with what to do, rather
// than failing: move it to floorLimited in module-runtime.ts with the first macOS that has it,
// update the guide's compatibility reference and run node test/runtime-contract.ts.
//
// What a run proves depends on the macOS it runs on, so it prints the version. On a later point
// release of macOS 26, as a developer's Mac and CI's macos-26 image usually have, it proves the
// declared surface is there, nothing a module never has is, and each later API is there once its
// macOS is. It can't show that macOS 26.0 lacks those later APIs, which is what the module config
// assumes, and only a run on 26.0 itself can, where every floor-limited API must be missing. That
// run is this test on its own: scripts/build-module-host.sh, then swift test with
// BIFROST_TEST_MODULE_HOST naming the host it built, --disable-sandbox and --filter
// RuntimeContractRealHostTests, or scripts/module-host-check/old-clients.sh for every real-host
// suite. The Xcode CI pins needs a later macOS than 26.0, so the 26.0 machine needs a toolchain
// that runs there and builds this package, which has to be checked first.

// What contract.json says the probe has to find, row by row in the probe's order.
private struct RuntimeContract: Decodable {
    enum Kind: String, Decodable {
        case global, member, probe, host, floorLimited, hostExcluded
    }

    // Why a module never has an API: the host keeps it away on every macOS, or JavaScriptCore
    // keeps it behind a feature flag that's off on every release of the minimum's major version.
    enum Reason: String, Decodable {
        case host, flag
    }

    struct Row: Decodable {
        let kind: Kind
        let name: String
        // The first macOS with the API, for one the minimum macOS lacks.
        var macOS: String? = nil
        // Why a module never has the API, for one in hostExcluded.
        var reason: Reason? = nil

        var key: String { "\(kind.rawValue) \(name)" }
    }

    let minimumMacOS: String
    // The lines the probe sends with the console's methods.
    let logs: [String]
    let rows: [Row]
}

// What the probe found: each row, whether its APIs were all there, which is nil when looking one
// up threw, and whether its check passed, which is nil for a row with no check or whose APIs
// weren't there, and every own property of globalThis.
private struct ContractReport: Decodable {
    struct Row: Decodable {
        let kind: String
        let name: String
        let present: Bool?
        var behaves: Bool? = nil
        var detail: String? = nil

        var key: String { "\(kind) \(name)" }
    }

    let rows: [Row]
    let globals: [String]
}

// A macOS version as its major, minor and patch numbers, any left out as 0, or nil for anything
// else, so a version the test can't read fails rather than reading as an early one.
private func macOSVersion(_ text: String) -> [Int]? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var numbers: [Int] = []
    for part in parts {
        guard !part.isEmpty, part.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(part)
        else { return nil }
        numbers.append(number)
    }
    return numbers + Array(repeating: 0, count: 3 - numbers.count)
}

// What one row's result means on the macOS running the test: the contract holds, it's broken,
// which fails the test, or a later major version has turned on something JavaScriptCore keeps
// behind a flag on the minimum's, which the test reports without failing.
private enum ContractVerdict: Equatable {
    case holds
    case broken(String)
    case changed(String)
}

private func verdict(
    of row: RuntimeContract.Row, seen: ContractReport.Row, on running: [Int], minimum: [Int]
) -> ContractVerdict {
    let version = running.map(String.init).joined(separator: ".")
    let detail = seen.detail.map { ": \($0)" } ?? ""
    guard let present = seen.present else {
        return .broken("Looking \(row.name) up threw\(detail)")
    }
    switch row.kind {
    case .global, .member:
        guard present else { return .broken("\(row.name) isn't there, though the config has it") }
        return .holds
    case .probe, .host:
        guard present else { return .broken("\(row.name) isn't there\(detail)") }
        return seen.behaves == true ? .holds : .broken("\(row.name) misbehaves\(detail)")
    case .floorLimited:
        guard let first = row.macOS, let from = macOSVersion(first) else {
            return .broken("\(row.name)'s macOS, \(row.macOS ?? "none"), isn't a version")
        }
        let due = !running.lexicographicallyPrecedes(from)
        guard present == due else {
            let should = due ? "have" : "lack"
            return .broken(
                "\(row.name) comes with macOS \(first), so \(version) should \(should) it")
        }
        guard !present || seen.behaves == true else {
            return .broken("\(row.name) misbehaves\(detail)")
        }
        return .holds
    case .hostExcluded:
        guard present else { return .holds }
        switch row.reason {
        case .host:
            return .broken(
                "\(row.name) is there on macOS \(version), though the host never gives it to a "
                    + "module, so the host, its JavaScriptCore options or its prelude has changed")
        case .flag:
            let found =
                "\(row.name) is there on macOS \(version), though module-runtime.ts says "
                + "JavaScriptCore keeps it behind a flag that's off. If this macOS turned it on, "
                + "move it to floorLimited with the first macOS that has it, which is \(version) "
                + "or earlier, update the guide's compatibility reference and run node "
                + "test/runtime-contract.ts."
            return running[0] > minimum[0] ? .changed(found) : .broken(found)
        case nil:
            return .broken("\(row.name) doesn't say why a module never has it")
        }
    }
}

private let contractManifest = ModuleManifest(
    id: "runtime-contract", name: "Runtime contract", framework: 1,
    panels: [ModulePanel(id: "main", title: "Main")])

private func contractFixture(_ name: String) throws -> Data {
    let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    return try Data(contentsOf: fixtures.appending(path: "RuntimeContract/\(name)"))
}

@MainActor
@Suite(
    "Runtime contract in the real host", .serialized, .testTimeLimit, .tags(.realProcess),
    .enabled(if: RealModuleHost.path != nil, "Needs a built host outside the test sandbox"))
struct RuntimeContractRealHostTests {
    // The probe logs its report as JSON in numbered parts, "runtime-contract-report 2/31 ...",
    // which come back in order, so the report is there once the last part is.
    private static let prefix = "runtime-contract-report "

    private static func parts(in lines: [String]) -> [String]? {
        let found = lines.filter { $0.hasPrefix(prefix) }.map { $0.dropFirst(prefix.count) }
        guard let first = found.first, let space = first.firstIndex(of: " "),
            let slash = first.firstIndex(of: "/"), slash < space,
            let total = Int(first[first.index(after: slash)..<space]), found.count == total
        else { return nil }
        var chunks: [String] = []
        for (index, part) in found.enumerated() {
            guard part.hasPrefix("\(index + 1)/\(total) ") else { return nil }
            chunks.append(String(part.dropFirst("\(index + 1)/\(total) ".count)))
        }
        return chunks
    }

    // The test to run on a real macOS 26.0 before minimum-runtime compatibility is declared
    // verified: there every floor-limited API has to be missing.
    @Test func theModuleRuntimeKeepsItsContractOnThisMacOS() async throws {
        let contract = try JSONDecoder().decode(
            RuntimeContract.self, from: contractFixture("contract.json"))
        let minimum = try #require(
            macOSVersion(contract.minimumMacOS), "The minimum macOS isn't a version")
        let probe = try contractFixture("probe.js")
        let host = try RealModuleHost.require()
        // How many lines a module may log at once is Heimdall's own rule, not the context's, and
        // with the clock standing still it never refills, so the probe gets room for its whole
        // report however long the contract grows.
        var limits = ModuleLimits.standard
        limits.logBurst = 10_000
        let log = Recorder<String>()
        let runtime = ModuleRuntime(
            manifest: contractManifest,
            code: ModuleCode(bytes: probe, sha256: ModuleCode.sha256(of: probe)), hostPath: host,
            environment: HostEnvironment(locale: "en-GB", timeZone: "Europe/London"),
            limits: limits, relay: ScreenRelay(wake: {}), clock: ManualClock(),
            log: { log.record($0) })
        let ends = Recorder<RuntimeEnd>()
        let ended = TestSignal()
        Task {
            ends.record(await runtime.run())
            ended.send()
        }
        // A host that ends early, as one that crashed does, ends the wait at once.
        await waitUntil { Self.parts(in: log.values) != nil || ended.sent }
        await runtime.stop()
        await ended.wait(for: "the end of the probe's run")
        #expect(ends.values == [.stopped])
        guard let chunks = Self.parts(in: log.values) else {
            Issue.record("No whole report came back. The log ended with \(log.values.suffix(5))")
            return
        }
        let report = try JSONDecoder().decode(
            ContractReport.self, from: Data(chunks.joined().utf8))

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let running = [os.majorVersion, os.minorVersion, os.patchVersion]
        let version = running.map(String.init).joined(separator: ".")
        // The probe checks exactly contract.json's rows, in its order.
        let expected = contract.rows.map(\.key)
        let found = report.rows.map(\.key)
        let (expectedKeys, foundKeys) = (Set(expected), Set(found))
        let missing = expected.filter { !foundKeys.contains($0) }
        let extra = found.filter { !expectedKeys.contains($0) }
        #expect(
            found == expected,
            Comment(
                rawValue: missing.isEmpty && extra.isEmpty
                    ? "The probe checked contract.json's rows in another order"
                    : "The probe's rows aren't contract.json's. Missing: "
                        + "\(missing.prefix(10)), extra: \(extra.prefix(10))"))
        let seen = Dictionary(report.rows.map { ($0.key, $0) }) { first, _ in first }
        var later: [String] = []
        var changed: [String] = []
        for row in contract.rows {
            guard let result = seen[row.key] else { continue }
            switch verdict(of: row, seen: result, on: running, minimum: minimum) {
            case .holds: break
            case .broken(let problem): Issue.record(Comment(rawValue: problem))
            case .changed(let news):
                changed.append(row.name)
                withKnownIssue { Issue.record(Comment(rawValue: news)) }
            }
            if row.kind == .floorLimited, result.present == true {
                later.append("\(row.name) (\(row.macOS ?? "?"))")
            }
        }
        for line in contract.logs {
            #expect(log.values.contains(line), "The console sent no \"\(line)\"")
        }

        // The record of what this macOS has, which is what makes a run on 26.0 worth keeping.
        let named = Set(contract.rows.map { String($0.name.prefix { $0 != "." }) })
        let others = report.globals.filter { !named.contains($0) }
        let list = { (names: [String]) in names.isEmpty ? "none" : names.joined(separator: ", ") }
        print(
            "Runtime contract on macOS \(version) "
                + "(\(ProcessInfo.processInfo.operatingSystemVersionString)), minimum "
                + "\(contract.minimumMacOS): \(contract.rows.count) rows checked. Later APIs "
                + "there: \(list(later)). Turned on since the minimum's major version: "
                + "\(list(changed)). Globals the contract doesn't name: \(list(others)).")
    }
}

// What each row's result means on a given macOS, without the host, so the cases a real Mac can't
// show today, such as a later major version, are checked too.
@Suite("Runtime contract verdicts")
struct RuntimeContractVerdictTests {
    private let minimum = [26, 0, 0]

    private func excluded(_ name: String, _ reason: RuntimeContract.Reason?)
        -> RuntimeContract.Row
    {
        RuntimeContract.Row(kind: .hostExcluded, name: name, reason: reason)
    }

    private func found(_ row: RuntimeContract.Row, present: Bool?, behaves: Bool? = nil)
        -> ContractReport.Row
    {
        ContractReport.Row(
            kind: row.kind.rawValue, name: row.name, present: present, behaves: behaves)
    }

    private func judge(_ row: RuntimeContract.Row, _ seen: ContractReport.Row, on running: [Int])
        -> ContractVerdict
    {
        verdict(of: row, seen: seen, on: running, minimum: minimum)
    }

    // What the host keeps away fails wherever it turns up, a later major version included.
    @Test func whatTheHostKeepsAwayFailsOnEveryMacOS() {
        let row = excluded("SharedArrayBuffer", .host)
        for running in [[26, 0, 0], [26, 6, 2], [27, 2, 0]] {
            guard case .broken(let problem) = judge(row, found(row, present: true), on: running)
            else {
                Issue.record("\(running) didn't fail")
                continue
            }
            #expect(problem.contains("the host never gives it to a module"))
        }
        #expect(judge(row, found(row, present: false), on: [27, 2, 0]) == .holds)
    }

    // What JavaScriptCore keeps behind a flag fails on any release of macOS 26, as a point release
    // that turned it on would break modules, and on a later major version it's reported with what
    // to do. Either way the message names the macOS and the remedy.
    @Test func whatAFlagKeepsAwayFailsOnTheMinimumsMajorAndIsReportedOnALaterOne() {
        let row = excluded("DisposableStack", .flag)
        let there = found(row, present: true)
        for running in [[26, 0, 0], [26, 6, 2]] {
            guard case .broken(let problem) = judge(row, there, on: running) else {
                Issue.record("\(running) didn't fail")
                continue
            }
            let version = running.map(String.init).joined(separator: ".")
            #expect(problem.contains("is there on macOS \(version)"))
            #expect(problem.contains("move it to floorLimited"))
        }
        guard case .changed(let news) = judge(row, there, on: [27, 2, 0]) else {
            Issue.record("macOS 27.2 didn't report it")
            return
        }
        #expect(news.contains("is there on macOS 27.2.0") && news.contains("27.2.0 or earlier"))
        #expect(news.contains("update the guide's compatibility reference"))
        #expect(news.contains("node test/runtime-contract.ts"))
        #expect(judge(row, found(row, present: false), on: [27, 2, 0]) == .holds)
        #expect(judge(excluded("Temporal", nil), there, on: [27, 2, 0]) != .holds)
    }

    // A floor-limited API is missing before its macOS and there from it, and a version the test
    // can't read fails rather than reading as an early one.
    @Test func aFloorLimitedApiFollowsTheRunningMacOS() {
        let row = RuntimeContract.Row(kind: .floorLimited, name: "Math.sumPrecise", macOS: "26.2")
        #expect(judge(row, found(row, present: false), on: [26, 0, 0]) == .holds)
        #expect(judge(row, found(row, present: true, behaves: true), on: [26, 2, 0]) == .holds)
        #expect(judge(row, found(row, present: true, behaves: true), on: [26, 0, 0]) != .holds)
        #expect(judge(row, found(row, present: false), on: [26, 10, 0]) != .holds)
        #expect(judge(row, found(row, present: true, behaves: false), on: [26, 6, 2]) != .holds)
        for bad in ["26.x", "26..2", "", "26.2.1.4", "+26.2", "26.2 "] {
            let odd = RuntimeContract.Row(kind: .floorLimited, name: "Math.sumPrecise", macOS: bad)
            #expect(judge(odd, found(odd, present: false), on: [26, 0, 0]) != .holds, "\(bad)")
            #expect(macOSVersion(bad) == nil, "\(bad)")
        }
        #expect(macOSVersion("26") == [26, 0, 0] && macOSVersion("26.4.1") == [26, 4, 1])
    }

    // A lookup that threw fails its row whatever the kind, so a getter that throws can't pass as
    // missing.
    @Test func aLookupThatThrewFailsEveryKind() {
        let rows = [
            RuntimeContract.Row(kind: .global, name: "Map"),
            RuntimeContract.Row(kind: .probe, name: "Promise.try"),
            RuntimeContract.Row(kind: .floorLimited, name: "Iterator.concat", macOS: "26.4"),
            excluded("fetch", .host), excluded("Temporal", .flag),
        ]
        for row in rows {
            #expect(judge(row, found(row, present: nil), on: [27, 2, 0]) != .holds, "\(row.key)")
        }
    }
}
