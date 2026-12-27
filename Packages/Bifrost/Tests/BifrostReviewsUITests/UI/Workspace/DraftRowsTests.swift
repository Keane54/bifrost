import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What you've written and not sent, as rows in Feedback (docs/behaviour/review-window.md, "Your
// draft").
@Suite("your draft in Feedback", .testTimeLimit, .tags(.window))
@MainActor
struct DraftRowsTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }

    init() throws { workspace = try Workspace() }

    private func note(_ line: Int, _ text: String, finished: Bool = true) throws -> DraftNote {
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let base = try #require(CommitID(String(repeating: "b", count: 40)))
        let place = FindingPlace(path: "Sources/File0.swift", line: line, side: .right)
        return DraftNote(
            anchor: Anchor(commit: commit, base: base, place: place, text: "let line"),
            text: text, finished: finished)
    }

    private func isOpen(_ row: String, in host: NSView) -> Bool? {
        host.element(row).map { row in
            let value: Any? = row.accessibilityValue?() ?? nil
            return value as? String == "Expanded"
        }
    }

    private func press(_ name: String, in host: NSView) {
        _ = host.element(name)?.accessibilityPerformPress?()
    }

    @Test func eachIsARowAndAnOpenBoxKeepsIt() async throws {
        let one = try note(3, "Why?")
        workspace.review.draft.comments = [one, try note(5, "And th", finished: false)]
        workspace.review.draft.summary = "All of it."
        page.open(try Workspace.key(1))
        page.section = .files
        await page.files.loading?.value
        page.section = .feedback
        let window = hosted(DraftView(page: page), NSSize(width: 800, height: 1200))
        defer { window.close() }
        let host = try #require(window.contentView)
        let rows = [
            "Whole pull request, You", "File0.swift:3, You", "File0.swift:5, Unfinished, You",
        ]
        func open() -> [Bool?] { rows.map { isOpen($0, in: host) } }
        await waitUntil { open() == [false, false, false] }
        #expect(host.element("3 not sent") != nil && host.element("Remove") == nil)
        press(rows[1], in: host)
        await waitUntil { open() == [false, true, false] && host.element("Remove") != nil }
        #expect(host.element("Edit") != nil && host.element("Open file") != nil)
        page.writing.edit(one.id)
        await waitUntil { host.element("Save") != nil }
        press(rows[1], in: host)
        try await Task.sleep(for: .milliseconds(20))
        #expect(open() == [false, true, false] && host.element("Save") != nil)
        page.writing.type(one.id, "Why not?")
        page.writing.finish(one.id)
        await waitUntil { host.element("Save") == nil }
        expectEqual(open(), [false, true, false])
    }

    // Delete is for what's on GitHub, there as well as here.
    @Test func filesHasTheSameWordForIt() async throws {
        let one = try note(3, "Why?")
        workspace.review.draft.comments = [one]
        page.open(try Workspace.key(1))
        page.section = .files
        let window = hosted(NoteView(id: one.id, page: page), NSSize(width: 800, height: 300))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("Remove") != nil }
        press("Remove", in: host)
        #expect(workspace.review.draft.comments.isEmpty && host.element("Delete") == nil)
    }
}
