import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The top of Overview, which is there before anything has been read
// (docs/behaviour/review-window.md, "What never moves").
@Suite("the top of Overview", .testTimeLimit)
@MainActor
struct OverviewHeadTests {
    // Where the lines added are, and how high the whole top is.
    private struct Place: Equatable {
        var added: NSRect
        var height: CGFloat
    }

    // SwiftUI's elements answer these calls without declaring the protocol.
    private func frame(in host: NSView, where isIt: (String) -> Bool) -> NSRect? {
        var next: [AnyObject] = [host]
        while let item = next.popLast() {
            let value: Any? = item.accessibilityValue?() ?? nil
            let texts = [item.accessibilityLabel?() ?? nil, value as? String]
            if texts.compactMap(\.self).contains(where: isIt),
                let frame = item.accessibilityFrame?(), frame.width > 0
            {
                return frame
            }
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        return nil
    }

    private func place(_ page: ReviewPage, _ row: PRQueueRow, width: CGFloat) async -> Place? {
        let host = NSHostingView(
            rootView: OverviewHead(row: row, page: page)
                .frame(width: width, alignment: .leading)
                .environment(\.accessibilityEnabled, true))
        let window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        var added: NSRect?
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            added = frame(in: host) { $0 == "+312" }
            return added != nil
        }
        return added.map { Place(added: $0, height: host.fittingSize.height) }
    }

    @Test(arguments: [360, 436, 700, 1180])
    func theCountsStayWhereTheyAre(_ width: CGFloat) async throws {
        let workspace = try Workspace()
        let page = workspace.page
        workspace.head.read.headRef = "a-branch-with-a-name-that-is-longer-than-most-of-them-are"
        var row = try Workspace.row(1)
        row.size = PRQueueRow.Size(added: 312, removed: 48)
        workspace.source.list.queue = PRQueue([row])
        let before = try #require(await place(page, row, width: width))
        #expect(page.facts.head == nil)
        // The list doesn't always have it.
        workspace.head.files = 3
        page.open(row.id)
        _ = try? await page.facts.headRead?.value
        #expect(page.facts.head?.value != nil)
        let after = try #require(await place(page, row, width: width))
        expectEqual(after, before)
        page.stop()
    }

    // Every row is as high as the others, whether it opens, leads somewhere or does neither, so
    // nothing under it moves when it says more.
    @Test func everyRowIsAsHigh() {
        func height(_ summary: String, opens: Bool?, _ press: (() -> Void)?) -> CGFloat {
            NSHostingView(
                rootView: PageRow(
                    name: "Merge status", summary: summary, isOpen: opens, press: press
                ) {
                    OverviewIconView(icon: .clock, size: OverviewLook.icon)
                }.frame(width: 576)
            ).fittingSize.height
        }
        let still = height("Loading", opens: nil, nil)
        expectEqual(height("integration-tests failed", opens: false) {}, still)
        expectEqual(height("From user-b", opens: nil) {}, still)
    }
}
