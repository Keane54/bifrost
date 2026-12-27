import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Overview and Feedback while a pull request loads: whatever is up stays where it is
// (docs/behaviour/review-window.md, "What never moves").
@Suite("Overview while it loads", .testTimeLimit)
@MainActor
struct OverviewLoadTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var body = "Why.\nWhat.\nHow.\n\nAnd the rest."
        var isYours = false
        var wantsChanges = false
        var failed: [String] = []
        // Something came after your review, which only the newest commit says, or the list too.
        var isPushed = false
        var isListed = false
        // Another commit with nothing new in it, such as a merge of the target.
        var hasNothingNew = false
        var hasReply = false
        var needsYou = false
        var hasTalkFirst = false
        var hasFailedTalk = false
    }

    nonisolated static let long = Array(
        repeating: "One customer in five asks for collection and can choose a point near them.",
        count: 12
    ).joined(separator: " ")

    nonisolated static let cases = [
        Case(testDescription: "three lines"),
        Case(testDescription: "a short one of yours", body: "Fixes the total.", isYours: true),
        Case(testDescription: "no description", body: ""),
        Case(
            testDescription: "a long one of yours, blocked", body: long, isYours: true,
            wantsChanges: true, failed: ["unit-tests", "lint"], hasReply: true),
        Case(
            testDescription: "a long one, blocked, with new commits", body: long,
            wantsChanges: true, failed: ["build"], isPushed: true),
        Case(
            testDescription: "new commits that the list has", body: "Fixes the total.",
            isPushed: true, isListed: true),
        Case(
            testDescription: "a commit with nothing new", body: "Fixes the total.",
            isPushed: true, hasNothingNew: true),
        Case(testDescription: "the card", body: "", hasReply: true, needsYou: true),
        Case(
            testDescription: "the conversations first", body: "", failed: ["build"],
            isPushed: true, hasTalkFirst: true),
        Case(testDescription: "no conversations", isPushed: true, hasFailedTalk: true),
    ]

    enum Column: CaseIterable { case overview, feedback }

    private struct Text: Equatable, CustomStringConvertible {
        var text: String
        var frame: NSRect
        var description: String { "\(text.prefix(40)) at \(frame)" }
    }

    // On a window that stays as large as it is, so the title is always at the same place.
    private func window(
        _ page: ReviewPage, _ column: Column = .overview, width: CGFloat
    ) throws -> NSWindow {
        let row = try #require(page.row)
        let window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 1400), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: Group {
                switch column {
                case .overview: OverviewContent(row: row, page: page)
                case .feedback: FeedbackContent(page: page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window.contentView = host
        return window
    }

    // Everything there is to read.
    private func texts(_ window: NSWindow) -> [Text] {
        (window.contentView?.elements { _ in true } ?? []).compactMap { item in
            let value: Any? = item.accessibilityValue?() ?? nil
            let words = [item.accessibilityLabel?() ?? nil, value as? String].compactMap(\.self)
            guard let text = words.first(where: { !$0.isEmpty }),
                let frame = item.accessibilityFrame?(), frame.width > 0
            else { return nil }
            return Text(text: text, frame: frame)
        }
    }

    // Once it's what's asked and two drawings in a row have the same.
    private func settled(
        _ window: NSWindow, when isIt: ([Text]) -> Bool = { _ in true }
    ) async -> [Text] {
        var last: [Text]?
        await waitUntil {
            let now = texts(window).filter { $0.text != "Loading\u{2026}" }
            defer { last = now }
            return now == last && isIt(now)
        }
        return last ?? []
    }

    // Whatever is up is still where it was. A row can say something else in its place.
    private func moved(_ before: [Text], _ after: [Text]) -> [Text] {
        before.filter { one in
            let same = after.filter { $0.text == one.text }
            return !(same.isEmpty ? after : same).contains { $0.frame == one.frame }
        }
    }

    private func gate(_ workspace: Workspace, failsTalk: Bool = false) -> (
        head: TestSignal, talk: TestSignal
    ) {
        let gates = (head: TestSignal(), talk: TestSignal())
        let (head, talk) = (workspace.links.head, workspace.links.talk)
        workspace.links.head = {
            _ = await gates.head.value(within: testWaitLimit)
            return try await head($0)
        }
        workspace.links.talk = {
            _ = await gates.talk.value(within: testWaitLimit)
            if failsTalk { throw GitHubError.timedOut }
            return try await talk($0)
        }
        return gates
    }

    @Test(arguments: cases, [560, 900] as [CGFloat])
    func nothingMoves(_ one: Case, _ width: CGFloat) async throws {
        for column in Column.allCases { try await nothingMoves(one, column, width: width) }
    }

    private func nothingMoves(_ one: Case, _ column: Column, width: CGFloat) async throws {
        let workspace = try Workspace()
        let page = workspace.page
        try fill(workspace, one)
        let gates = gate(workspace, failsTalk: one.hasFailedTalk)
        page.open(try Workspace.key(1))
        let window = try window(page, column, width: width)
        defer {
            page.stop()
            window.close()
        }
        let first = await settled(window)
        if one.hasTalkFirst {
            gates.talk.send()
            await page.facts.talkRead?.value
        } else {
            gates.head.send()
            _ = try? await page.facts.headRead?.value
        }
        let half = await settled(window)
        gates.head.send()
        gates.talk.send()
        _ = try? await page.facts.headRead?.value
        await page.facts.talkRead?.value
        let read = await settled(window) { $0.count > half.count }
        page.files.load()
        await page.files.loading?.value
        await page.files.counting?.value
        let whole = await settled(window) { !$0.contains { $0.text.hasSuffix(", Loading") } }
        expectEqual(page.files.changes, .shown)
        // The comparison only changes what a row says.
        expectEqual(whole.count, read.count)
        for (before, after) in [(first, half), (half, read), (read, whole)] {
            expectEqual(moved(before, after), [], "\(column): \(before) then \(after)")
        }
    }

    // One that's quick would only flash.
    @Test func itOnlySaysLoadingWhenItTakesAWhile() async throws {
        let workspace = try Workspace()
        let page = workspace.page
        workspace.talk.body = "What it does."
        let gates = gate(workspace)
        page.open(try Workspace.key(1))
        let window = try window(page, width: 900)
        defer {
            page.stop()
            window.close()
        }
        func says(_ text: String) -> Bool { window.contentView?.element(text) != nil }
        #expect(says("Change 1") && !says("Loading\u{2026}"))
        await waitUntil { says("Loading\u{2026}") }
        gates.head.send()
        gates.talk.send()
        await waitUntil { !says("Loading\u{2026}") && says("What it does.") }
    }

    private func fill(_ workspace: Workspace, _ one: Case) throws {
        let (pr, now) = (try Workspace.key(1), Workspace.now)
        let you = "user-a"
        let author = one.isYours ? you : "user-b"
        workspace.source.list.account = you
        var row = try Workspace.row(1)
        row.title = "Let customers choose a collection point at checkout, and remember the last one"
        (row.author, row.isYours) = (author, one.isYours)
        row.size = PRQueueRow.Size(added: 312, removed: 48)
        if one.isListed { row.others = [PRReason("2 new commits", at: now, about: .commits)] }
        workspace.source.list.queue = PRQueue([row])

        workspace.head.files = 3
        workspace.head.read.author = author
        workspace.head.read.checks = HeadChecks(
            rollup: one.failed.isEmpty ? .passed : .failing,
            checks: one.failed.map {
                HeadCheck(name: $0, outcome: .failed("FAILURE"), source: .status)
            }, onHead: true)
        workspace.talk.author = author
        workspace.talk.body = one.body
        if one.wantsChanges {
            workspace.talk.decisions = [
                .init(login: "user-c", userID: nil, isBot: false, state: .changesRequested)
            ]
        }
        workspace.review.notes = [PrivateNote(anchor: nil, text: "Ask about it.")]
        if one.hasReply {
            let said = PRComment(
                id: try #require(NodeID("C1")), databaseID: 1,
                author: Author(login: "user-c", isBot: false, association: .member),
                body: "Is this still needed?", createdAt: now.addingTimeInterval(-60))
            workspace.talk.comments = [said]
        }
        if one.isPushed {
            workspace.reviewed = [pr]
            let old = try #require(CommitID(String(repeating: "0", count: 40)))
            workspace.review.lastReview = ReviewedVersion(
                commit: old, base: ReviewedBase(branch: "main", mergeBases: [old]),
                at: now.addingTimeInterval(-7200))
            let compare = workspace.links.compare
            let commits = one.hasNothingNew ? nil : try Workspace.newCommits(["One", "Two"])
            workspace.links.compare = { now, scope in
                var made = try await compare(now, scope)
                guard scope == .sinceReview else { return made }
                (made.says, made.commits) = (.since, commits)
                return made
            }
        }
        if one.needsYou {
            workspace.source.agent = AgentFacts(
                row: try AgentWorkTests.row(.toReview(.trustNeeded)))
        }
    }
}
