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
        page.open(row.id)
        _ = try? await page.facts.headRead?.value
        page.files.load()
        await waitUntil { page.files.left?.all.total == 3 }
        #expect(page.facts.head?.value != nil)
        let after = try #require(await place(page, row, width: width))
        expectEqual(after, before)
        page.stop()
    }

    // On somebody else's the description is over what there is to do, and it's only there after
    // that. A click on a point has to land where it was aimed, so one of three lines moves nothing.
    @Test func thePointsStayWhereTheyAre() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        let gate = TestSignal()
        workspace.talk.body = "Why.\nWhat.\nHow.\n\nAnd the rest."
        let talk = workspace.links.talk
        workspace.links.talk = {
            _ = await gate.value(within: testWaitLimit)
            return try await talk($0)
        }
        page.open(try Workspace.key(1))
        defer { page.stop() }
        let host = NSHostingView(
            rootView: DescriptionView(page: page, isShort: true)
                .frame(width: 576, alignment: .leading)
                .environment(\.accessibilityEnabled, true))
        let window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: 576, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        func height(with text: String, without gone: String) async -> CGFloat? {
            let isThere = await waitUntil {
                host.layoutSubtreeIfNeeded()
                return frame(in: host) { $0 == text } != nil
                    && frame(in: host) { $0 == gone } == nil
            }
            return isThere ? host.fittingSize.height : nil
        }
        let (loading, more) = ("Loading\u{2026}", "Show more")
        let before = try #require(await height(with: loading, without: more))
        gate.send()
        expectEqual(await height(with: more, without: loading), before)
    }
}
