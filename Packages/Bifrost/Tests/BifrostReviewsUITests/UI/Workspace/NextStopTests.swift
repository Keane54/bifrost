import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostWindows

// M and Shift+M in the window (docs/behaviour/review-window.md, "Files"). The order by itself is in
// ReviewWalkTests, and what you see when you get there in LandingTests.
@Suite("going to the next conversation or finding", .testTimeLimit, .tags(.window))
@MainActor
struct NextStopTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }

    init() throws { workspace = try Workspace() }

    private func path(_ file: Int) -> String { "Sources/File\(file).swift" }

    // Without a line it's outdated.
    private func thread(
        _ id: String, _ file: Int, _ line: Int?, isResolved: Bool = false
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: path(file), line: line,
                comments: [
                    PRComment(
                        id: try #require(NodeID("C\(id)")), databaseID: 1,
                        author: Author(login: "user-b", isBot: false, association: .member),
                        body: "Why?", createdAt: Workspace.now)
                ]), isOutdated: line == nil, diffHunk: "@@ -1 +3 @@\n+a", viewerCanReply: true,
            side: .right, viewerCanResolve: true)
    }

    // F0, F1 and so on.
    private func find(_ places: [FindingPlace?]) throws {
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let base = try #require(CommitID(String(repeating: "b", count: 40)))
        let all = places.map { Finding(kind: .bug, place: $0, body: "Why?", onDiff: $0 != nil) }
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "", note: "", summary: "", findings: all),
            id: "run", commit: commit, at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [base]))
        run.findings = all.enumerated().map { SavedFinding(id: "F\($0)", $1, lines: "let line") }
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
    }

    // Opens it on Overview, and waits until the ones in the code have their lines.
    private func start(_ review: ReviewWindow, inCode: Int) async throws {
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        await workspace.stay()
        await review.settle {
            page.files.changes == .shown && page.walk.stops.count { $0.line != nil } == inCode
        }
    }

    private var stops: [String] { page.walk.stops.map(\.card.text) }

    // Presses it, and says where that took you: "conversation:T1, files".
    private func press(_ review: ReviewWindow, back: Bool = false) async throws -> String {
        try review.press("m", back ? [.shift] : [])
        let stop = page.lastStop?.stop
        if let line = stop?.line {
            await review.settle {
                page.files.reading.caret == line && page.files.reading.currentLine != nil
            }
        }
        return "\(stop?.card.text ?? "nowhere"), \(page.section)"
    }

    @Test(arguments: ReviewSection.allCases)
    func itGoesThroughTheCodeFromAnyView(_ section: ReviewSection) async throws {
        workspace.talk.threads = [try thread("T1", 1, 30), try thread("T2", 2, 5, isResolved: true)]
        try find([FindingPlace(path: path(1), line: 60, side: .right, startLine: 58)])
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 2)
        page.section = section
        expectEqual(try await press(review), "conversation:T1, files")
        expectEqual(try await press(review), "finding:F0, files")
        #expect(page.findings.unfolded == ["F0"])
        // Round it goes, and back.
        expectEqual(try await press(review), "conversation:T1, files")
        expectEqual(try await press(review, back: true), "finding:F0, files")
        expectEqual(try await press(review, back: true), "conversation:T1, files")
        // It's an ordinary line to be on, so R answers what's there.
        try review.press("r")
        expectEqual(workspace.review.draft.replies.map(\.conversation.text), ["T1"])
        // Nothing but that was written.
        #expect(workspace.review.viewed.isEmpty && workspace.review.draft.resolves.isEmpty)
    }

    @Test func itPassesWhatYouHaveDealtWith() async throws {
        let ids = try ["T1", "T2"].map { try #require(NodeID($0)) }
        workspace.talk.threads = [try thread("T1", 0, 10), try thread("T2", 1, 20)]
        try find([FindingPlace(path: path(2), line: 5, side: .right)])
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 3)
        expectEqual(try await press(review), "conversation:T1, files")
        page.writing.resolve(ids[0], true)
        expectEqual(stops, ["conversation:T2", "finding:F0"])
        expectEqual(try await press(review), "conversation:T2, files")
        // A reply you've only started still wants something from you.
        page.writing.reply(to: ids[1])
        page.writing.dropFocus()
        #expect(stops.contains("conversation:T2"))
        let reply = try #require(workspace.review.draft.replies.first)
        page.writing.type(reply.id, "It's on purpose.")
        page.writing.finish(reply.id)
        expectEqual(stops, ["finding:F0"])
        page.findings.dismiss("F0")
        #expect(stops.isEmpty && !review.menuState.can(.nextStop))
        try review.press("m")
        expectEqual(page.lastStop?.stop.card.text, "conversation:T2")
        page.files.undo.undo()
        await review.settle { page.walk.stops.first?.line != nil }
        expectEqual(try await press(review), "finding:F0, files")
        page.writing.resolve(ids[0], false)
        expectEqual(stops, ["conversation:T1", "finding:F0"])
    }

    // The ones without a line come after the code, and then it starts with the code again.
    @Test func whatTheCodeDoesNotHaveIsInOverview() async throws {
        workspace.talk.threads = [
            try thread("T1", 0, nil), try thread("T2", 1, 20), try thread("T3", 2, nil),
        ]
        try find([nil])
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 1)
        for there in [
            "conversation:T2, files", "conversation:T3, overview", "conversation:T1, overview",
            "finding:F0, overview", "conversation:T2, files",
        ] {
            expectEqual(try await press(review), there)
        }
    }

    @Test func aFileThatIsNotInTheListIsInOverview() async throws {
        workspace.reviewed = [try Workspace.key(1)]
        workspace.links.compare = { now, scope in
            Workspace.comparison(now, scope, files: scope == .sinceReview ? 2 : 3)
        }
        workspace.talk.threads = [try thread("T1", 2, 10)]
        // A line that's gone, so on the left.
        try find([FindingPlace(path: path(0), line: 5, side: .left)])
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 0)
        #expect(page.files.isSince)
        expectEqual(try await press(review), "conversation:T1, overview")
        expectEqual(try await press(review), "finding:F0, overview")
        // View on it would lead nowhere, and it has to be in the list there.
        #expect(!page.isInCode(finding: "F0"))
        page.section = .files
        try review.press("s")
        await review.settle { page.walk.stops.allSatisfy { $0.line != nil } }
        #expect(page.isInCode(finding: "F0") && stops == ["finding:F0", "conversation:T1"])
        expectEqual(try await press(review), "conversation:T1, files")
        page.files.filter = "File0"
        expectEqual(page.walk.stops.map { $0.line != nil }, [true, false])
        page.files.filter = ""
        page.files.toggleViewed(path(2), goes: false)
        page.files.hidesViewed = true
        page.files.go(to: path(0))
        expectEqual(page.walk.stops.map { $0.line != nil }, [true, false])
    }

    // MARK: - The count in the bar

    private func bar(_ width: Double) -> NSWindow {
        hosted(FilesBar(page: page), NSSize(width: width, height: 40))
    }

    @Test func theCountIsWhatIsLeftAndAClickGoesThere() async throws {
        workspace.talk.threads = [try thread("T1", 0, 10), try thread("T2", 1, nil)]
        try find([FindingPlace(path: path(2), line: 5, side: .right)])
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 2)
        let bar = bar(900)
        defer { bar.close() }
        let host = try #require(bar.contentView)
        let label = "Next conversation or finding"
        func says(_ text: String) async {
            await waitUntil {
                let value: Any? = host.element(label)?.accessibilityValue?() ?? nil
                return value as? String == text
            }
        }
        await says("3 open")
        page.writing.resolve(try #require(NodeID("T1")), true)
        await says("2 open")
        expectEqual(host.element(label)?.accessibilityPerformPress?(), true)
        await waitUntil { page.lastStop?.stop.card == .finding("F0") }
        expectEqual(page.section, .files)
        page.findings.dismiss("F0")
        page.writing.resolve(try #require(NodeID("T2")), true)
        await waitUntil { host.element(label) == nil }
    }

    // "remaining" is the first thing that goes.
    @Test func whatIsLeftToViewIsShortWithoutRoom() async throws {
        workspace.talk.threads = [try thread("T1", 0, 10)]
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 1)
        for (width, text) in [(900.0, "3 files remaining"), (400, "3 files")] {
            let bar = bar(width)
            defer { bar.close() }
            let host = try #require(bar.contentView)
            await waitUntil { host.element(text) != nil }
            #expect(host.element("Next conversation or finding") != nil)
        }
    }

    // MARK: - All pull requests

    // You'd be somewhere else without having seen it.
    @Test func behindTheTableItDoesNothing() async throws {
        workspace.talk.threads = [try thread("T1", 1, 30)]
        let review = workspace.window()
        defer { review.window.close() }
        try await start(review, inCode: 1)
        #expect(review.menuState.can(.nextStop) && review.menuState.can(.previousStop))
        try review.press("0")
        #expect(!review.menuState.can(.nextStop) && !review.menuState.can(.previousStop))
        try review.press("m")
        try review.press("m", [.shift])
        #expect(page.showsTable && page.section == .overview && page.lastStop == nil)
    }
}
