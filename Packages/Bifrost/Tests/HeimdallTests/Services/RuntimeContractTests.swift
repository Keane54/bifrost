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
// host's globals is there and behaves, every API the table says a module never has is missing,
// and every API the minimum macOS lacks is there exactly when the Mac running the test is at or
// past the macOS that brings it, and behaves when it is. node
// modules/framework/test/runtime-contract.ts makes both files from module-runtime.ts, the module
// config and runtime-probes.ts, and a test there holds them to those, so this can't fall behind
// the table.
//
// What a run proves depends on the macOS it runs on, so it prints the version. On a later point
// release of macOS 26, as a developer's Mac and CI's macos-26 image usually have, it proves the
// declared surface is there, nothing a module never has is, and each later API is there once its
// macOS is. It can't show that macOS 26.0 lacks those later APIs, which is what the module config
// assumes, and only a run on 26.0 itself can, where every floor-limited API must be missing. That
// run is this test on its own: scripts/build-module-host.sh, then swift test with
// BIFROST_TEST_MODULE_HOST naming the host it built, --disable-sandbox and --filter
// RuntimeContractRealHostTests, or scripts/module-host-check/old-clients.sh for every real-host
// suite.

// What contract.json says the probe has to find, row by row in the probe's order.
private struct RuntimeContract: Decodable {
    enum Kind: String, Decodable {
        case global, member, probe, host, floorLimited, hostExcluded
    }

    struct Row: Decodable {
        let kind: Kind
        let name: String
        // The first macOS with the API, for one the minimum macOS lacks.
        let macOS: String?

        var key: String { "\(kind.rawValue) \(name)" }
    }

    let minimumMacOS: String
    // The lines the probe sends with the console's methods.
    let logs: [String]
    let rows: [Row]
}

// What the probe found: each row, whether its APIs were all there, and whether its check passed,
// which is nil for a row with no check or whose APIs weren't there, and every own property of
// globalThis.
private struct ContractReport: Decodable {
    struct Row: Decodable {
        let kind: String
        let name: String
        let present: Bool
        let behaves: Bool?
        let detail: String?

        var key: String { "\(kind) \(name)" }
    }

    let rows: [Row]
    let globals: [String]
}

private let contractManifest = ModuleManifest(
    id: "runtime-contract", name: "Runtime contract", framework: 1,
    panels: [ModulePanel(id: "main", title: "Main")])

private func contractFixture(_ name: String) throws -> Data {
    let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    return try Data(contentsOf: fixtures.appending(path: "RuntimeContract/\(name)"))
}

// True when the running macOS is the version given or later, comparing major, minor and patch.
private func isAtLeast(_ running: OperatingSystemVersion, _ version: String) -> Bool {
    let wanted = version.split(separator: ".").map { Int($0) ?? 0 }
    let parts = (0..<3).map { $0 < wanted.count ? wanted[$0] : 0 }
    let have = [running.majorVersion, running.minorVersion, running.patchVersion]
    return !have.lexicographicallyPrecedes(parts)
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
        let probe = try contractFixture("probe.js")
        let host = try RealModuleHost.require()
        let log = Recorder<String>()
        let runtime = ModuleRuntime(
            manifest: contractManifest,
            code: ModuleCode(bytes: probe, sha256: ModuleCode.sha256(of: probe)), hostPath: host,
            environment: HostEnvironment(locale: "en-GB", timeZone: "Europe/London"),
            limits: .standard, relay: ScreenRelay(wake: {}), clock: ManualClock(),
            log: { log.record($0) })
        let run = Task { await runtime.run() }
        #expect(await waitUntil { Self.parts(in: log.values) != nil })
        await runtime.stop()
        #expect(await ended(run) == .stopped)
        let chunks = try #require(Self.parts(in: log.values), "No report in \(log.values)")
        let report = try JSONDecoder().decode(
            ContractReport.self, from: Data(chunks.joined().utf8))

        let running = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(running.majorVersion).\(running.minorVersion).\(running.patchVersion)"
        // The probe checks exactly contract.json's rows, in its order.
        #expect(report.rows.map(\.key) == contract.rows.map(\.key))
        let found = Dictionary(report.rows.map { ($0.key, $0) }) { first, _ in first }
        var later: [String] = []
        for row in contract.rows {
            guard let seen = found[row.key] else { continue }
            let detail = seen.detail.map { ": \($0)" } ?? ""
            switch row.kind {
            case .global, .member:
                #expect(seen.present, "\(row.name) isn't there, though the module config has it")
            case .probe, .host:
                #expect(seen.present, "\(row.name) isn't there\(detail)")
                #expect(!seen.present || seen.behaves == true, "\(row.name) misbehaves\(detail)")
            case .floorLimited:
                let first = try #require(row.macOS, "\(row.name) has no macOS")
                let due = isAtLeast(running, first)
                let should = due ? "have it" : "lack it"
                #expect(
                    seen.present == due,
                    "\(row.name) comes with macOS \(first), so \(version) should \(should)")
                #expect(!seen.present || seen.behaves == true, "\(row.name) misbehaves\(detail)")
                if seen.present { later.append("\(row.name) (\(first))") }
            case .hostExcluded:
                #expect(!seen.present, "\(row.name) is there, though a module should never have it")
            }
        }
        for line in contract.logs {
            #expect(log.values.contains(line), "The console sent no \"\(line)\"")
        }

        // The record of what this macOS has, which is what makes a run on 26.0 worth keeping.
        let named = Set(contract.rows.map { String($0.name.prefix { $0 != "." }) })
        let others = report.globals.filter { !named.contains($0) }
        print(
            "Runtime contract on macOS \(version) "
                + "(\(ProcessInfo.processInfo.operatingSystemVersionString)), minimum "
                + "\(contract.minimumMacOS): \(contract.rows.count) rows checked. Later APIs "
                + "there: \(later.isEmpty ? "none" : later.joined(separator: ", ")). Globals "
                + "the contract doesn't name: "
                + (others.isEmpty ? "none" : others.joined(separator: ", ")) + ".")
    }
}
