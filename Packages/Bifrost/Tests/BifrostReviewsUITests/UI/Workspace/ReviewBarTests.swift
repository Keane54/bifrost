// The bar over the open pull request: its number, its four views, the main button and More
// (docs/behaviour/review-window.md, "The bar and the panels").
import AppKit
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostWindows

@MainActor
@Suite("the bar", .testTimeLimit)
struct ReviewBarTests {
    private let workspace: Workspace
    private let state = ReviewBarState()
    private let pr: PRKey
    private var page: ReviewPage { workspace.page }

    init() throws {
        workspace = try Workspace()
        pr = try Workspace.key(1)
        page.open(pr)
    }

    private func bar(_ width: CGFloat = 1000) -> NSWindow {
        hosted(
            ReviewBar(page: page, state: state, search: SearchBox("Search")).frame(height: 40),
            NSSize(width: width, height: 40))
    }

    private func press(_ name: String, in window: NSWindow) async throws {
        let host = try #require(window.contentView)
        try #require(await waitUntil { host.element(name) != nil })
        expectEqual(host.element(name)?.accessibilityPerformPress?(), true)
    }

    // An own pull request that Bifrost can resolve the conflicts of.
    private func conflicts() throws {
        var row = try Workspace.row(1)
        row.isYours = true
        workspace.source.list.queue = PRQueue([row])
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.mine(.comments, .conflicts(nil))) { $0.resolvable = true })
    }

    private func conversation(_ id: String, isResolved: Bool = false) throws -> FullThread {
        let comment = PRComment(
            id: try #require(NodeID("\(id)_1")), databaseID: 1,
            author: Author(login: "user-b", isBot: false, association: .member), body: "Why?",
            createdAt: Workspace.now)
        return FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: "Sources/File0.swift",
                line: 2, reviewID: nil, comments: [comment]),
            isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right,
            viewerCanResolve: true)
    }

    // Three that were on their way when Bifrost quit.
    private func unfinished() throws -> Submission {
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        var submission = Submission(
            try (1...4).map {
                .resolve(
                    ResolveTick(
                        conversation: try #require(NodeID("T_\($0)")), lastSeen: Workspace.now))
            }, account: "user-a", commit: commit, mergeBases: [], target: "main", known: [],
            at: Workspace.now)
        submission.operations[0].state = .sent
        return submission
    }

    // MARK: - What it does

    @Test func theNumberOpensItOnGitHub() async throws {
        var commands: [ReviewCommand] = []
        state.run = { commands.append($0) }
        workspace.links.openOnGitHub = { _ in }
        let window = bar()
        defer { window.close() }
        try await press("Open #1 on GitHub", in: window)
        try await press("Feedback", in: window)
        expectEqual(commands, [.openOnGitHub, .feedback])
    }

    @Test func theMainButtonGoesWhereItSays() async throws {
        let window = bar()
        defer { window.close() }
        try await press("Review", in: window)
        expectEqual(page.section, .files)
        page.section = .overview
        try conflicts()
        try await press("Resolve conflicts", in: window)
        expectEqual(workspace.commands, [.resolveNow(pr)])
    }

    // What you haven't dealt with yet. A view without any has no number.
    @Test func theViewsSayHowMuchIsLeft() async throws {
        #expect(ReviewSection.allCases.allSatisfy { page.count($0) == nil })
        workspace.talk.threads = [
            try conversation("T_1"), try conversation("T_2", isResolved: true),
        ]
        await workspace.poll()
        workspace.review.draft.summary = "Nearly there"
        workspace.source.agent = AgentFacts()
        workspace.review.keep(try AgentWorkTests.run("a", findings: 2))
        page.files.load()
        await waitUntil { page.count(.files) == 3 }
        // Two findings, a conversation and the summary.
        expectEqual(page.count(.feedback), 4)
    }

    // One you've started can be done by now, and nobody knows before its files are here.
    @Test func itWaitsForTheFilesOfAReviewYouStarted() async throws {
        #expect(page.mainAction?.text == "Review" && page.mainAction?.isOn == true)
        for file in 0..<3 {
            workspace.review.viewed["Sources/File\(file).swift"] = ViewedMark(
                old: nil, new: String(repeating: "a", count: 40))
        }
        page.open(try Workspace.key(2))
        page.open(pr)
        #expect(page.mainAction?.text == "Continue review" && page.mainAction?.isOn == false)
        page.files.load()
        await waitUntil { page.mainAction?.text == "Submit review" }
        // With a file you haven't viewed the review goes on.
        workspace.files = 4
        page.files.load(latest: true)
        await waitUntil {
            page.mainAction?.text == "Continue review" && page.mainAction?.isOn == true
        }
    }

    // MARK: - More

    // What can't act isn't there, apart from Submit.
    @Test func moreHasWhatCanActNow() async throws {
        workspace.head.read.headRef = "one-key"
        var copied: [String] = []
        workspace.links.copy = { copied.append($0) }
        let window = hosted(
            VStack { MoreItems(page: page, state: state) }, NSSize(width: 300, height: 500))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("Submit review") != nil }
        for name in ["Request review", "Update branch", "Open on GitHub", "Copy commit"] {
            #expect(host.element(name) == nil, "\(name)")
        }
        expectEqual(host.element("Submit review")?.isAccessibilityEnabled?(), false)
        await workspace.poll()
        try await press("Copy branch name", in: window)
        try await press("Copy commit", in: window)
        expectEqual(copied, ["one-key", String(repeating: "a", count: 40)])
        #expect(host.element("Add note") != nil && host.element("Keyboard shortcuts") != nil)
    }

    @Test func addNoteOpensOneWhereYouSeeIt() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        review.split.bar.addNote()
        #expect(page.section == .feedback && page.notes.all.count == 1)
        let note = try #require(page.notes.all.first?.id)
        #expect(page.notes.isOpen(note, in: .feedback))
        page.section = .files
        review.split.bar.addNote()
        #expect(page.notes.isOpen(note, in: .panel))
        #expect(page.section == .files && page.panelTab == .mine)
        #expect(!review.split.notesItem.isCollapsed && page.notes.all.count == 1)
    }

    // What you type next is the note, wherever you were. A box that opens behind another view would
    // leave the keyboard with the window, and O would open the pull request on GitHub.
    @Test(arguments: [ReviewSection.overview, .feedback, .checks])
    func addNoteHasTheKeyboard(_ from: ReviewSection) async throws {
        var opened: [PRKey] = []
        workspace.links.openOnGitHub = { opened.append($0) }
        let review = workspace.window()
        defer { review.window.close() }
        await page.facts.talkRead?.value
        page.section = from
        await review.settle { review.split.content.section == from }
        review.split.bar.addNote()
        expectEqual(page.section, .feedback)
        await review.settle {
            review.window.firstResponder is WritingTextView && page.writing.focus == nil
        }
        try review.press("o")
        try review.press("]")
        #expect(opened.isEmpty && page.pr == pr)
    }

    // MARK: - A draft that isn't safe

    // It's in the same place on every view, and gives that back once the draft is saved.
    @Test func aDraftThatIsNotSafeIsAlwaysInView() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        let main = review.split.main
        // How far what's under the bar is from the top.
        func top() -> CGFloat { main.view.bounds.height - main.panels.view.frame.height }
        #expect(await review.settle { top() == 40 })
        workspace.source.trouble = .unsaved
        for section in ReviewSection.allCases {
            page.section = section
            #expect(await review.settle { top() == 74 }, "\(section)")
        }
        // The table has none of your drafts.
        page.wantsTable = true
        #expect(await review.settle { main.view.bounds.height - main.all.view.frame.height == 40 })
        page.wantsTable = false
        workspace.source.trouble = nil
        #expect(await review.settle { top() == 40 })

        workspace.source.trouble = .unsaved
        let line = hosted(DraftNotice(page: page), NSSize(width: 543, height: 34))
        defer { line.close() }
        let host = try #require(line.contentView)
        await waitUntil { host.element(DraftTrouble.unsaved.message) != nil }
    }

    // MARK: - How wide it is

    // What's left for you comes in later than the bar, and you may be about to click a view.
    @Test(arguments: [420, 543, 620, 900, 1600] as [CGFloat])
    func theViewsStayWhereTheyAre(_ width: CGFloat) async throws {
        func places() async throws -> [NSRect] {
            let window = bar(width)
            defer { window.close() }
            let host = try #require(window.contentView)
            var places: [NSRect] = []
            await waitUntil {
                places = ReviewSection.allCases.compactMap {
                    host.element($0.title)?.accessibilityFrame?()
                }
                return places.count == 4 && places.allSatisfy { $0.width > 0 }
            }
            return places.map { window.convertFromScreen($0) }
        }
        #expect(ReviewSection.allCases.allSatisfy { page.count($0) == nil })
        let before = try await places()
        workspace.talk.threads = try (0..<12).map { try conversation("T_\($0)") }
        workspace.files = 120
        workspace.head.read.checks = HeadChecks(
            rollup: .failing, checks: [try CheckLogsTests.check(11)], onHead: true)
        await workspace.poll()
        page.files.load()
        await waitUntil { page.count(.files) == 120 }
        #expect(page.count(.feedback) == 12 && page.checkMark == .failed)
        expectEqual(try await places(), before)
    }

    private enum Longest: CaseIterable { case review, conflicts, comments, submission }

    // The window has 900 at the least. The list takes 280 to 480 of that, 356 unless you drag it,
    // and without it the window's own buttons are in the bar.
    @Test(
        arguments: Longest.allCases,
        [(420, false), (543, false), (620, false), (900, true), (1600, false)])
    private func itFitsInTheNarrowestWindow(
        _ button: Longest, size: (width: CGFloat, isListHidden: Bool)
    ) async throws {
        workspace.talk.threads = try (0..<12).map { try conversation("T_\($0)") }
        workspace.files = 120
        workspace.links.openOnGitHub = { _ in }
        state.isListHidden = size.isListHidden
        var name = "Review"
        switch button {
        case .review: break
        case .conflicts:
            try conflicts()
            name = "Resolve conflicts"
        case .comments:
            var row = try Workspace.row(1)
            row.isYours = true
            workspace.source.list.queue = PRQueue([row])
            workspace.review.draft.summary = "Ready"
            name = "Submit comments, 1 not sent"
        case .submission:
            workspace.review.submission = try unfinished()
            name = try #require(workspace.review.submissionCount?.text)
        }
        await workspace.poll()
        page.files.load()
        await waitUntil { page.count(.files) == 120 }
        let window = bar(size.width)
        defer { window.close() }
        let host = try #require(window.contentView)
        func frame(_ name: String) -> NSRect? {
            guard let frame = host.element(name)?.accessibilityFrame?(), frame.width > 0 else {
                return nil
            }
            return window.convertFromScreen(frame)
        }
        // SwiftUI doesn't give a test the menu, so the room for that is taken off at the end.
        let names = ["Open #1 on GitHub", "Overview", "Feedback", "Files", "Checks", name]
        await waitUntil {
            let frames = names.compactMap(frame)
            guard frames.count == names.count else { return false }
            return zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX }
                && frames[0].minX >= 20 && frames[names.count - 1].maxX <= size.width - 46
        }
    }
}
