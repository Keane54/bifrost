// The agent's button in the bar and its strip in Overview, each pressed in a window
// (docs/behaviour/review-window.md, "The agent's work").
import AppKit
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@Suite("the agent's buttons", .testTimeLimit)
@MainActor
struct AgentButtonsTests {
    private static let height: CGFloat = 800
    private let workspace: Workspace
    private let window: NSWindow
    private let host: NSView
    private let pr: PRKey

    // SwiftUI doesn't give a test the buttons in a scroll view, so the strip is here once more.
    private struct Strip: View {
        let page: ReviewPage

        var body: some View {
            if let work = page.agentWork { AgentStrip(work: work, page: page) }
        }
    }

    // The bar over Overview, with the accessibility tree on to find the buttons in.
    init() throws {
        UITestApp.prepare()
        workspace = try Workspace()
        pr = try Workspace.key(1)
        let page = workspace.page
        page.open(pr)
        host = NSHostingView(
            rootView: VStack(spacing: 0) {
                ReviewBar(page: page, state: ReviewBarState(), search: SearchBox("Search"))
                    .frame(height: 40)
                Strip(page: page)
                OverviewView(page: page)
            }
            .environment(\.accessibilityEnabled, true))
        let rect = NSRect(x: 0, y: 0, width: 1280, height: Self.height)
        window = SnapshotWindow(
            contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host.frame = rect
        window.contentView = host
    }

    // SwiftUI's elements answer these calls without declaring the protocol.
    private func elements(_ text: String) -> [AnyObject] {
        var next: [AnyObject] = [host]
        var found: [AnyObject] = []
        while let item = next.popLast() {
            let value: Any? = item.accessibilityValue?() ?? nil
            if (item.accessibilityLabel?() ?? nil) == text || value as? String == text {
                found.append(item)
            }
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        return found
    }

    private func frame(_ text: String) -> NSRect? {
        elements(text).compactMap { $0.accessibilityFrame?() }.first { $0.width > 0 }
            .map(window.convertFromScreen)
    }

    @discardableResult
    private func settle(
        sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async -> Bool {
        await waitUntil(sourceLocation: sourceLocation) {
            host.layoutSubtreeIfNeeded()
            return condition()
        }
    }

    private func click(
        _ label: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try #require(
            await settle(sourceLocation: sourceLocation) { frame(label) != nil },
            sourceLocation: sourceLocation)
        // A SwiftUI button takes no made-up mouse in a window that was never on the screen.
        let button = elements(label).first { ($0.accessibilityRole?() ?? nil) == .button }
        expectEqual(button?.accessibilityPerformPress?(), true, sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }

    private func show(
        _ state: RowState, session: AgentFacts.Session? = nil,
        _ change: (inout ReviewRow) -> Void = { _ in }
    ) throws {
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(state, change), session: session, since: Workspace.now)
        if session != nil { workspace.links.openSession = { _ in {} } }
    }

    // One state for each command, and the button that runs it.
    @Test func everyCommandHasItsButton() async throws {
        defer { window.close() }
        try show(.toReview(.waitingForYou))
        try await click("Start review")
        try show(.toReview(.queued))
        try await click("Cancel")
        try show(.toReview(.reviewing), session: .open)
        try await click("Stop")
        try show(.toReview(.failed("No")))
        await settle { elements("Try again").count == 2 }
        try await click("Try again")
        expectEqual(
            workspace.commands,
            [
                .review(pr), .cancelReview(pr), .stopSession(pr), .review(pr),
            ])
        try show(.mine(.comments, .error("No")))
        try await click("Try again")
        try show(.mine(.comments, .waiting)) { $0.waiting = 2 }
        try await click("Address with Huginn")
        try show(.mine(.comments, .waiting)) { $0.laterCopilot = 2 }
        await settle { frame("From Copilot\u{2019}s latest review.") != nil }
        try await click("Address with Huginn")
        try show(.mine(.comments, .conflicts(nil))) { $0.resolvable = true }
        try await click("Resolve conflicts")
        try show(.mine(.comments, .queued))
        try await click("Cancel")
        expectEqual(
            Array(workspace.commands.dropFirst(4)),
            [
                .tryAgain(pr), .handleNow(pr), .handleCopilot(pr), .resolveNow(pr),
                .cancelRequest(pr),
            ])
    }

    @Test func theButtonInTheBarDoesTheFirstOfThem() async throws {
        defer { window.close() }
        workspace.page.section = .files
        try show(.toReview(.waitingForYou))
        try await click("Review with Huginn")
        expectEqual(workspace.commands, [.review(pr)])
        // While it works a click opens the session and stops nothing.
        var opened = 0
        try show(.toReview(.reviewing), session: .open)
        workspace.links.openSession = { _ in { opened += 1 } }
        try await click("Reviewing")
        #expect(opened == 1 && workspace.commands.count == 1)
        // The findings are in Overview.
        try show(.toReview(.draftReady))
        workspace.review.keep(try AgentWorkTests.run("a", findings: 2))
        try await click("2 findings")
        expectEqual(workspace.page.section, .overview)
    }

    // The list can have changed under an open menu.
    @Test func onlyWhatIsOnOfferRuns() throws {
        defer { window.close() }
        try show(.toReview(.reviewing))
        for item in ReviewsMenuItem.allCases { workspace.page.run(.item(item)) }
        #expect(workspace.commands.isEmpty)
        try show(.toReview(.waitingForYou))
        workspace.links.readsOnly = true
        for item in ReviewsMenuItem.allCases { workspace.page.run(.item(item)) }
        #expect(workspace.commands.isEmpty)
    }

    // The strip is in Overview itself as well, under the title, however wide that is. A test can't
    // count on finding what's in a scroll view in the accessibility tree (on GitHub's runner it
    // never came), so this looks for the agent's colour in what Overview draws.
    @Test(arguments: [1400, 800] as [CGFloat])
    func overviewHasTheStrip(width: CGFloat) async throws {
        window.close()
        let overview = NSHostingView(rootView: OverviewView(page: workspace.page))
        let rect = NSRect(x: 0, y: 0, width: width, height: Self.height)
        let window = SnapshotWindow(
            contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        overview.frame = rect
        window.contentView = overview
        defer { window.close() }
        func agentPixels() -> Int {
            overview.layoutSubtreeIfNeeded()
            guard let image = Snapshot.image(of: overview, background: .black) else { return -1 }
            let bytes = Snapshot.pixels(image)
            return stride(from: 0, to: bytes.count, by: 4).count {
                let (red, green, blue) = (bytes[$0], bytes[$0 + 1], bytes[$0 + 2])
                return blue > red && red > green && blue - green > 20
            }
        }
        expectEqual(agentPixels(), 0)
        try show(.toReview(.waitingForYou))
        // Its edge alone is more than this.
        await waitUntil { agentPixels() > Int(width) }
        workspace.source.agent = nil
        await waitUntil { agentPixels() == 0 }
    }

    // The list takes 280 of the 900 the window has at the least.
    @Test func itFitsInTheNarrowestWindow() async throws {
        defer { window.close() }
        try show(.toReview(.waitingForYou))
        for width: CGFloat in [620, 700, 900, 1600] {
            window.setContentSize(NSSize(width: width, height: Self.height))
            try #require(
                await settle {
                    guard let button = frame("Review with Huginn"), let tab = frame("Checks"),
                        let submit = frame("Submit review\u{2026}")
                    else { return false }
                    return tab.maxX <= button.minX && button.maxX + 20 <= submit.minX
                        && submit.maxX <= width
                })
        }
    }
}
