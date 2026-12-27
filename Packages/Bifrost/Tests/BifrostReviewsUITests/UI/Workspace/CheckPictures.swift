// With BIFROST_PICTURES=1 this saves what Checks looks like in each of its states to
// .build/pictures/checks, for a person to look at. A picture isn't compared, as macOS draws it.
import AppKit
import BifrostLook
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite(
    "pictures of Checks", .serialized, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct CheckPictures {
    private static let raw = """
        > checkout-client@4.18.0 test
        > vitest run

         RUN  v5.1.2 /home/runner/work/checkout/checkout

         ✓ src/cart/tax.test.ts (18 tests) 22ms
         ✓ src/cart/provider.test.ts (9 tests) 41ms
        Using npm_TOKEN for the registry
        ⎯⎯⎯⎯⎯⎯⎯ Failed Tests 1 ⎯⎯⎯⎯⎯⎯⎯
         FAIL  Sources/File1.swift > total > adds the tax once
        AssertionError: expected 146.41 to be 121 // Object.is equality

        - Expected
        + Received

        - 121
        + 146.41

         ❯ Sources/File1.swift:14:31
             12|   it('adds the tax once', () => {
             13|     const cart = [{ price: 100 }]
             14|     expect(total(cart, 0.21)).toBe(121)
               |                               ^
             15|   })

         Test Files  1 failed | 12 passed (13)
              Tests  1 failed | 88 passed (89)
           Duration  4.12s
        ##[error]Process completed with exit code 1.
        """

    // The log as GitHub would give it, read by Bifrost's own reader.
    static func log(
        _ step: String, _ text: String = raw, workflow: String = "test",
        files: [String] = ["Sources/File1.swift"], time: TimeInterval = 72
    ) -> CheckLog {
        let token = "npm_" + String(repeating: "a", count: 36)
        let data = Data(text.replacing("npm_TOKEN", with: token).utf8)
        return CheckLog(
            job: JobRead(workflow: workflow, time: time), step: step,
            body: .text(LogText.read(data, files: LogFiles(files))))
    }

    static func save(
        _ name: String, width: Double = 900, height: Double = 900, _ checks: [HeadCheck],
        _ logs: [Int: CheckLog] = [:],
        _ change: (Workspace) async throws -> Void = { _ in }
    ) async throws {
        let workspace = try Workspace()
        workspace.head.read.checks = HeadChecks(rollup: .failing, checks: checks, onHead: true)
        workspace.links.checkLog = { _, job in
            guard let log = logs[job.value] else { throw GitHubError.timedOut }
            return log
        }
        let page = workspace.page
        page.open(try Workspace.key(1))
        _ = try await page.facts.headRead?.value
        page.files.load()
        await page.files.loading?.value
        try await change(workspace)
        try await save(name, width: width, height: height, page)
    }

    static func save(
        _ name: String, width: Double = 900, height: Double = 420, _ page: ReviewPage
    ) async throws {
        let view = NSHostingView(
            rootView: ChecksView(page: page).frame(width: width, height: height)
                .background(SoftLook.page.color).preferredColorScheme(.dark))
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        // It's never ordered in, so nothing comes up on the screen.
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        defer { window.close() }
        await waitUntil {
            window.layoutIfNeeded()
            return page.logs.reads.isEmpty
                && page.logs.jobs.prefix(CheckLogs.mostAtOnce)
                    .allSatisfy(page.logs.logs.keys.contains)
        }
        window.layoutIfNeeded()
        let folder = try Repo.root().appending(path: ".build/pictures/checks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = try #require(Snapshot.image(of: view, background: .black))
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    static let passed = ["build", "lint"].map {
        HeadCheck(name: $0, outcome: .passed, source: .app("ci"))
    }

    @Test func theLogs() async throws {
        let check = try CheckLogsTests.check(11, "test")
        let optional = try CheckLogsTests.check(12, "coverage", need: .notRequired)
        try await Self.save("log-reason", [check] + Self.passed, [11: Self.log("unit tests")])
        try await Self.save(
            "log-more", height: 1100, [check], [11: Self.log("unit tests")]
        ) { $0.page.logs.showMore(try #require(JobID(11))) }
        try await Self.save("log-narrow", width: 520, [check], [11: Self.log("unit tests")])
        let coverage = """
            All files          |   78.24 |    71.90 |   80.11 |
            ERROR: Coverage for lines (78.24%) does not meet global threshold (80%)
            ##[error]Process completed with exit code 1.
            """
        try await Self.save(
            "log-no-reason", [check, optional],
            [
                11: Self.log(
                    "types", "src/other.ts(3,14): error TS2304: Cannot find name 'rate'.",
                    files: ["src/other.ts"], time: 9),
                12: Self.log("coverage", coverage),
            ])
        try await Self.save(
            "log-elsewhere", [check],
            [11: Self.log("integration", "2 suites failed. Output: build/reports/unit.xml")])
        let other = HeadCheck(
            name: "ci/deploy-preview", outcome: .failed("ERROR"), source: .status,
            url: URL(string: "https://ci.example.com/1"))
        try await Self.save(
            "log-not-there",
            [check, optional, try CheckLogsTests.check(13, "docs"), other],
            [
                11: CheckLog(job: JobRead(time: 72), step: "unit tests", body: .gone),
                12: CheckLog(body: .none),
            ])
    }
    // As wide as the page is in a window of 1280 and of 900 with the list, in the soft dark.
    @Test func theRows() async throws {
        let some = [
            try CheckLogsTests.check(11, "integration-tests"),
            try CheckLogsTests.check(12, "lint", need: .notRequired),
            HeadCheck(
                name: "build", outcome: .running, source: .app("ci"),
                url: URL(string: "https://github.com/Owner/repo/runs/1")),
        ]
        let passed = (1...9).map {
            HeadCheck(name: "suite \($0)", outcome: .passed, source: .status)
        }
        let skipped = [
            HeadCheck(
                name: "nightly", outcome: .passed, source: .app("ci"),
                url: URL(string: "https://github.com/Owner/repo/runs/2"), passedAs: .skipped)
        ]
        let logs = [
            11: Self.log("integration tests"),
            12: Self.log(
                "lint", "src/other.ts(3,14): error TS2304: Cannot find name 'rate'.",
                files: ["src/other.ts"], time: 9),
        ]
        for width in [924.0, 544] {
            try await Self.save(
                "rows-\(Int(width))", width: width, some + passed + skipped, logs
            ) { $0.page.logs.fold(try #require(JobID(12))) }
        }
        let required = passed.map {
            var check = $0
            check.need = .required
            return check
        }
        try await Self.save("rows-all-passed", width: 924, height: 420, required) {
            $0.head.read.checks.rollup = .passed
            await $0.poll()
        }
    }
}
