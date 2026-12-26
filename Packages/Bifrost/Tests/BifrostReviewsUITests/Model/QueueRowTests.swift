import BifrostReviews
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviewsUI

struct QueueRowTests {
    @Test func onlyWholeReasonsAreShown() {
        func fitting(_ widths: [Double], in width: Double) -> Int {
            QueueRow.fitting(widths, gap: 10, more: 20, in: width)
        }
        expectEqual(fitting([], in: 100), 0)
        expectEqual(fitting([40, 40], in: 90), 2)
        // The second would fit by itself, but not with "+1" after it.
        expectEqual(fitting([40, 40, 40], in: 100), 1)
        expectEqual(fitting([40, 40, 40], in: 120), 2)
        // One that's too long is cut off, as the row says something at least.
        expectEqual(fitting([400, 40], in: 100), 1)
    }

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

    // The queue has less room, and it only knows how many commits there are of the open one.
    @MainActor @Test func theQueueSaysItShorter() throws {
        var row = try Workspace.row(1, .forReview)
        var checks = PRReason("lint failed", isBad: true, about: .checks)
        checks.short = "1 check failed"
        row.others = [checks, PRReason("New commits since Huginn\u{2019}s review", about: .commits)]
        func reasons(_ commits: NewCommits?) -> [QueueRow.Reason] {
            QueueRow(row, isOpen: true, newCommits: commits, now: Workspace.now, zone: .gmt)
                .reasons.filter { $0.text != "Review requested" }
        }
        expectEqual(
            reasons(nil).map(\.text), ["lint failed", "New commits since Huginn\u{2019}s review"])
        expectEqual(reasons(nil)[0].inQueue, "1 check failed")
        let known = reasons(try Workspace.newCommits(["One", "Two", "Three"]))[1]
        #expect(known.inQueue == "3 new commits" && known.tone == .new)
        let replaced = reasons(try Workspace.newCommits(["One"], isReplaced: true))[1]
        expectEqual(replaced.inQueue, "Commits replaced")
    }

    // The queue goes first, then the files.
    @Test func theCodeKeepsItsWidth() {
        expectEqual(room(.code, 1280), Self.all)
        expectEqual(room(.code, 1100), PanelRoom(list: false, files: true, notes: false))
        expectEqual(room(.code, 800), Self.none)
        expectEqual(room(.codeSideBySide, 1280), Self.none)
        expectEqual(room(.codeSideBySide, 1300), PanelRoom(list: false, files: true, notes: false))
        expectEqual(room(.codeSideBySide, 1800), Self.all)
        expectEqual(room(.other, 900), Self.all)
    }

    @Test func notesPushTheQueueAway() {
        let wants = PanelRoom(list: true, files: true, notes: true)
        expectEqual(room(.other, 1280, wants: wants), wants)
        expectEqual(room(.other, 1100, wants: wants).list, false)
        expectEqual(room(.code, 1280, wants: wants).list, false)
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
