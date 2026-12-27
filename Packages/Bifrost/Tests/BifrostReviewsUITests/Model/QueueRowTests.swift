import BifrostReviews
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviewsUI

struct QueueRowTests {
    @Test func theColumnsFillTheTable() {
        for width in [900.0, 1149, 1150, 1280, 1800] {
            let columns = TableColumns(width: width)
            let others =
                TableColumns.left + TableColumns.right + TableColumns.step + TableColumns.badge
                + TableColumns.repo + TableColumns.age
                + (columns.hasAuthorAndSize ? TableColumns.author + TableColumns.size : 0)
                + TableColumns.gap * (columns.hasAuthorAndSize ? 6 : 4)
            expectEqual(columns.title + columns.reasons + others, width)
            #expect(columns.reasons >= 150 && columns.title > columns.reasons)
            expectEqual(columns.hasAuthorAndSize, (width >= 1150))
        }
    }

    // MARK: - The panels

    private static let all = PanelRoom(list: true, files: true, notes: false)
    private static let none = PanelRoom(list: false, files: false, notes: false)

    private func room(
        _ page: PanelRoom.Page, _ width: Double, wants: PanelRoom = all, reading: Bool = false,
        pinned: PanelRoom = none, session: Double = 0
    ) -> PanelRoom {
        PanelRoom(
            wants: wants, page: page, reading: reading, pinned: pinned, width: width,
            listWidth: PanelRoom.list, filesWidth: PanelRoom.files, notesWidth: PanelRoom.notes,
            session: session)
    }

    // Only what's ready to merge is green.
    @MainActor @Test func theStepSaysHowItStands() throws {
        for group in PRGroup.allCases {
            let row = QueueRow(
                try Workspace.row(1, group), isOpen: false, unsent: nil, now: Workspace.now,
                zone: .gmt)
            expectEqual(row.isReady, (group == .readyToMerge))
        }
    }

    @MainActor @Test func theIconIsInTheWordsToo() throws {
        func row(_ state: PRLifecycle, isDraft: Bool = false, why: String = "Why") throws
            -> QueueRow
        {
            var row = try Workspace.row(1, .waiting)
            (row.state, row.isDraft, row.reason) = (state, isDraft, PRReason(why))
            return QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt)
        }
        #expect(try row(.open).badge == .open && row(.open).tip.hasPrefix("Change 1\nWhy"))
        let draft = try row(.open, isDraft: true)
        #expect(draft.badge == .draft && draft.tip.hasPrefix("Change 1\nDraft\nWhy"))
        #expect(draft.spoken.hasPrefix("Change 1. Draft. Why"))
        #expect(try row(.merged, isDraft: true, why: "Merged").tip.hasPrefix("Change 1\nMerged\nu"))
        try expectEqual(row(.closed).badge.title, "Closed")
    }

    // Its heading says what it waits for, so the row only says what's its own.
    @MainActor @Test func aRowInWaitingAddsWhatsItsOwn() throws {
        var row = try Workspace.row(1, .waiting)
        (row.wait, row.waitsFor) = (.review, "user-b and 1 more")
        let made = QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt)
        expectEqual(made.reasons.map(\.text), ["user-b and 1 more"])
        #expect(made.tip.hasPrefix("Change 1\nAwaiting review\nuser-b and 1 more"))
        #expect(made.spoken.hasPrefix("Change 1. Awaiting review. user-b and 1 more"))
        // One that's held there says what it is now.
        row.group = .forReview
        let moved = QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt)
        #expect(moved.wait == nil && moved.step == "View")
        // Among somebody else's drafts yours says so.
        (row.group, row.isYours) = (.drafts, true)
        expectEqual(QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt).author, "You")
    }

    // MARK: - The list

    private func lead(_ row: PRQueueRow, _ commits: NewCommits? = nil) -> QueueRow.Lead? {
        QueueRow(row, isOpen: false, newCommits: commits, now: Workspace.now, zone: .gmt).lead
    }

    // In its short words, and the tip has the others and all of it. New commits are yours to look
    // at, and the failed check of somebody else's is theirs.
    @MainActor @Test func theListShowsOneReason() throws {
        var row = try Workspace.row(1, .forReview)
        row.reason.isSaid = true
        #expect(lead(row) == nil)
        var checks = PRReason("lint failed", isBad: true, about: .checks)
        checks.short = "1 check failed"
        var commits = PRReason("New commits since Huginn\u{2019}s review", about: .commits)
        commits.short = "New commits"
        row.others = [checks]
        #expect(lead(row) == .init(text: "1 check failed", tone: .bad, icon: .failed))
        row.others = [checks, commits]
        #expect(lead(row) == .init(text: "New commits", tone: .new, icon: .commits))
        let tip = QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt).tip
        for text in ["lint failed", commits.text, "Review requested"] {
            #expect(tip.contains(text))
        }
        // How many there are is only known while it's open.
        row.others = [commits]
        #expect(lead(row) == .init(text: "New commits", tone: .new, icon: .commits))
        let three = try Workspace.newCommits(["One", "Two", "Three"])
        expectEqual(lead(row, three)?.text, "3 new commits")
        let other = try Workspace.newCommits(["One"], isReplaced: true)
        expectEqual(lead(row, other)?.text, "Commits replaced")
        // It's red where it's yours to know, and what's Huginn's is always purple.
        (row.group, row.others) = (.reviewed, [checks])
        expectEqual(lead(row)?.tone, .plain)
        row.others = [PRReason("Review ready", about: .findings)]
        #expect(lead(row)?.tone == .agent && lead(row)?.icon == .agent)
        row.others = [PRReason("Fix ready", about: .fixes)]
        #expect(lead(row)?.tone == .agent && lead(row)?.icon == .fix)
    }

    // Your own row has no author, so without a reason its last line would be empty.
    @MainActor @Test func aRowAlwaysSaysSomething() throws {
        var row = try Workspace.row(1, .readyToMerge)
        row.reason = PRReason("Ready to merge", step: .merge, isSaid: true, icon: .approved)
        #expect(lead(row) == nil)
        row.isYours = true
        #expect(lead(row) == .init(text: "Ready to merge", tone: .ready, icon: .approved))
        // That it's a draft is only the first thing to say when there's nothing else.
        (row.group, row.isDraft) = (.needsAttention, true)
        expectEqual(lead(row)?.text, "Draft")
        row.others = [PRReason("user-b commented", step: .reply, about: .words)]
        #expect(lead(row) == .init(text: "user-b commented", tone: .plain, icon: .talk))
        // Without the small headings, one that waits says what for.
        (row.group, row.wait) = (.waiting, .changes)
        row.reason = PRReason("You requested changes", isSaid: true)
        expectEqual(lead(row)?.text, "You requested changes")
    }

    // MARK: - What there's room for

    // The list goes first, then the files.
    @Test func theCodeKeepsItsWidth() {
        expectEqual(room(.code, 1280), Self.all)
        expectEqual(room(.code, 1100), PanelRoom(list: false, files: true, notes: false))
        expectEqual(room(.code, 800), Self.none)
        expectEqual(room(.codeSideBySide, 1280), Self.none)
        expectEqual(room(.codeSideBySide, 1300), PanelRoom(list: false, files: true, notes: false))
        expectEqual(room(.codeSideBySide, 1800), Self.all)
        expectEqual(room(.other, 900), Self.all)
    }

    // The panel at the right is only beside the code, so nothing makes room for it elsewhere.
    @Test func notesPushTheListAway() {
        let wants = PanelRoom(list: true, files: true, notes: true)
        for page in [PanelRoom.Page.other, .fix] {
            expectEqual(room(page, 1100, wants: wants), Self.all)
        }
        expectEqual(
            room(.code, 1280, wants: wants), PanelRoom(list: false, files: true, notes: true))
        expectEqual(room(.code, 1800, wants: wants), wants)
    }

    @Test func theSessionAtTheSideTakesTheListsRoom() {
        expectEqual(room(.other, 1280, session: 432).list, false)
        let listGone = PanelRoom(list: false, files: true, notes: false)
        expectEqual(room(.code, 1280, session: 432), listGone)
        expectEqual(room(.code, 1728, session: 432), Self.all)
    }

    @Test func whatYouAskForStays() {
        let pinned = PanelRoom(list: true, files: false, notes: false)
        expectEqual(room(.codeSideBySide, 1280, pinned: pinned), pinned)
        let wants = PanelRoom(list: true, files: true, notes: true)
        let reading = room(.code, 1800, wants: wants, reading: true)
        expectEqual(reading, Self.none)
    }
}
