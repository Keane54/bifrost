// Huginn's card and what's its own in the bar, each pressed in a window
// (docs/behaviour/review-window.md, "Huginn's card" and "Huginn's work").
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
                // SwiftUI doesn't give a test the buttons in a scroll view, so it's here once more.
                HuginnCard(page: page)
                HuginnMenuItems(page: page)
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

    private func frame(_ text: String) -> NSRect? {
        host.elements(text).compactMap { $0.accessibilityFrame?() }.first { $0.width > 0 }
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
        let button = host.elements(label).first { ($0.accessibilityRole?() ?? nil) == .button }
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

    // The ones that start something are on the card.
    @Test func theCardStartsIt() async throws {
        defer { window.close() }
        try show(.toReview(.waitingForYou))
        try await click("Start review")
        try show(.toReview(.failed("No")))
        try await click("Try again")
        try show(.mine(.comments, .error("No")))
        try await click("Try again")
        expectEqual(workspace.commands, [.review(pr), .review(pr), .tryAgain(pr)])
        // Off in this build, with the button still there.
        workspace.links.readsOnly = true
        try show(.toReview(.waitingForYou))
        await settle { frame("Start review") != nil }
        expectEqual(workspace.commands.count, 3)
    }

    // One state for each of the others, which are in its menu.
    @Test func everyOtherCommandRuns() async throws {
        defer { window.close() }
        try show(.toReview(.queued))
        try await click("Cancel")
        try show(.toReview(.reviewing), session: .open)
        try await click("Stop session")
        try show(.mine(.comments, .waiting)) { $0.waiting = 2 }
        try await click("Address comments")
        try show(.mine(.comments, .waiting)) { $0.laterCopilot = 2 }
        try await click("Address Copilot comments")
        try show(.mine(.comments, .conflicts(nil))) { $0.resolvable = true }
        try await click("Resolve conflicts")
        try show(.mine(.comments, .queued))
        try await click("Cancel")
        expectEqual(
            workspace.commands,
            [
                .cancelReview(pr), .stopSession(pr), .handleNow(pr), .handleCopilot(pr),
                .resolveNow(pr), .cancelRequest(pr),
            ])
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

    // The card is in Feedback as well, at the top, however wide that is. A test can't
    // count on finding what's in a scroll view in the accessibility tree (on GitHub's runner it
    // never came), so this looks for the agent's colour in what Feedback draws.
    @Test(arguments: [1400, 800] as [CGFloat])
    func feedbackHasTheCard(width: CGFloat) async throws {
        window.close()
        let feedback = NSHostingView(rootView: FeedbackView(page: workspace.page))
        let rect = NSRect(x: 0, y: 0, width: width, height: Self.height)
        let window = SnapshotWindow(
            contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        feedback.frame = rect
        window.contentView = feedback
        defer { window.close() }
        func agentPixels() -> Int {
            feedback.layoutSubtreeIfNeeded()
            guard let image = Snapshot.image(of: feedback, background: .black) else { return -1 }
            let bytes = Snapshot.pixels(image)
            return stride(from: 0, to: bytes.count, by: 4).count {
                let (red, green, blue) = (bytes[$0], bytes[$0 + 1], bytes[$0 + 2])
                return blue > red && red > green && blue - green > 20
            }
        }
        expectEqual(agentPixels(), 0)
        try show(.toReview(.waitingForYou))
        // The line at its left alone is more than this.
        await waitUntil { agentPixels() > 100 }
        workspace.source.agent = nil
        await waitUntil { agentPixels() == 0 }
    }
}
