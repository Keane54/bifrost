// The rows of Checks and what a click on each does (docs/behaviour/review-window.md, "Checks").
import AppKit
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("the rows of Checks", .tags(.window), .testTimeLimit)
struct ChecksViewTests {
    private let workspace: Workspace
    private let opened = Recorder<URL>()

    init() throws { workspace = try Workspace() }

    private static func other(
        _ name: String, _ outcome: CheckOutcome, passedAs: PassedAs? = nil,
        hasPage: Bool = true
    ) -> HeadCheck {
        HeadCheck(
            name: name, outcome: outcome, source: .status,
            url: hasPage ? URL(string: "https://ci.example.com/\(name)") : nil, passedAs: passedAs)
    }

    private func show(_ checks: [HeadCheck]) async throws -> NSWindow {
        workspace.head.read.checks = HeadChecks(rollup: .failing, checks: checks, onHead: true)
        workspace.links.checkLog = { _, _ in CheckLogsTests.log() }
        workspace.page.open(try Workspace.key(1))
        _ = try await workspace.page.facts.headRead?.value
        workspace.page.logs.look()
        let opened = opened
        return hosted(
            ChecksContent(page: workspace.page)
                .environment(
                    \.openURL,
                    OpenURLAction {
                        opened.record($0)
                        return .handled
                    }),
            NSSize(width: 900, height: 900))
    }

    private func press(_ name: String, in window: NSWindow) async throws {
        let host = try #require(window.contentView)
        try #require(await waitUntil { host.element(name) != nil })
        expectEqual(host.element(name)?.accessibilityPerformPress?(), true)
    }

    // A job opens its log, and what has none here opens its page.
    @Test func aClickOpensTheLogOrThePage() async throws {
        let window = try await show([
            try CheckLogsTests.check(11, "unit-tests"),
            Self.other("deploy-preview", .failed("ERROR")), Self.other("e2e", .running),
            Self.other("docs", .running, hasPage: false),
        ])
        defer { window.close() }
        let host = try #require(window.contentView)
        let text = try #require(CheckLogsTests.log().text)
        let lines = CheckText.lines(text.shown(more: 0), text)
        // The step is beside the lines of its log.
        await waitUntil { host.element(lines) != nil && host.element("unit tests") != nil }
        try await press("unit-tests, 1m 12s", in: window)
        await waitUntil { host.element(lines) == nil }
        try await press("deploy-preview", in: window)
        try await press("e2e, Running", in: window)
        expectEqual(
            opened.values.map(\.absoluteString),
            ["https://ci.example.com/deploy-preview", "https://ci.example.com/e2e"])
        #expect(host.element("docs, Running") != nil)
        #expect(host.element("View") == nil && host.element("View e2e") == nil)
    }

    // The ones that need nothing from you are two rows, and what's in them opens its page too.
    @Test func thePassedAndTheSkippedOnesAreFolded() async throws {
        let window = try await show([
            Self.other("deploy-preview", .failed("ERROR")), Self.other("build", .passed),
            Self.other("lint", .passed), Self.other("nightly", .passed, passedAs: .skipped),
            Self.other("size", .passed, passedAs: .neutral),
        ])
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("2 passed") != nil }
        #expect(host.element("build") == nil && host.element("nightly, Skipped") == nil)
        try await press("2 passed", in: window)
        try await press("build", in: window)
        #expect(host.element("nightly, Skipped") == nil)
        try await press("2 skipped or neutral", in: window)
        try await press("nightly, Skipped", in: window)
        #expect(host.element("size, Neutral") != nil)
        expectEqual(opened.values.map(\.lastPathComponent), ["build", "nightly"])
    }
}
