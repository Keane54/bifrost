import BifrostReviews
import Foundation
import Testing

@testable import BifrostWindows

struct QueueRowTests {
    @Test func onlyWholeReasonsAreShown() {
        func fitting(_ widths: [Double], in width: Double) -> Int {
            QueueRow.fitting(widths, gap: 10, more: 20, in: width)
        }
        #expect(fitting([], in: 100) == 0)
        #expect(fitting([40, 40], in: 90) == 2)
        // The second would fit by itself, but not with "+1" after it.
        #expect(fitting([40, 40, 40], in: 100) == 1)
        #expect(fitting([40, 40, 40], in: 120) == 2)
        // One that's too long is cut off, as the row says something at least.
        #expect(fitting([400, 40], in: 100) == 1)
    }

    @Test func theColumnsFillTheTable() {
        for width in [900.0, 1149, 1150, 1280, 1800] {
            let columns = TableColumns(width: width)
            let others =
                TableColumns.left + TableColumns.right + TableColumns.step + TableColumns.repo
                + TableColumns.age
                + (columns.hasAuthorAndSize ? TableColumns.author + TableColumns.size : 0)
                + TableColumns.gap * (columns.hasAuthorAndSize ? 6 : 4)
            #expect(columns.title + columns.reasons + others == width)
            #expect(columns.reasons >= 150 && columns.title > columns.reasons)
            #expect(columns.hasAuthorAndSize == (width >= 1150))
        }
    }

    // MARK: - The panels

    private static let all = PanelRoom(list: true, files: true, notes: false)
    private static let none = PanelRoom(list: false, files: false, notes: false)

    private func room(
        _ page: PanelRoom.Page, _ width: Double, wants: PanelRoom = all, reading: Bool = false,
        pinned: PanelRoom = none
    ) -> PanelRoom {
        PanelRoom(
            wants: wants, page: page, reading: reading, pinned: pinned, width: width,
            listWidth: PanelRoom.list, filesWidth: PanelRoom.files, notesWidth: PanelRoom.notes)
    }

    // Only what's ready to merge is green.
    @MainActor @Test func theStepSaysHowItStands() throws {
        for group in PRGroup.allCases {
            let row = QueueRow(
                try Workspace.row(1, group), isOpen: false, unsent: nil, now: Workspace.now,
                zone: .gmt)
            #expect(row.isReady == (group == .readyToMerge))
        }
    }

    // The queue has less room, and it only knows how many commits there are of the open one.
    @MainActor @Test func theQueueSaysItShorter() throws {
        var row = try Workspace.row(1, .forReview)
        var checks = PRReason("lint failed", isBad: true, about: .checks)
        checks.short = "1 check failed"
        row.others = [checks, PRReason("New commits since agent review", about: .commits)]
        func reasons(_ commits: NewCommits?) -> [QueueRow.Reason] {
            QueueRow(row, isOpen: true, newCommits: commits, now: Workspace.now, zone: .gmt)
                .reasons.filter { $0.text != "Review requested" }
        }
        #expect(reasons(nil).map(\.text) == ["lint failed", "New commits since agent review"])
        #expect(reasons(nil)[0].inQueue == "1 check failed")
        let known = reasons(NewCommits(count: 3, titles: [], at: nil))[1]
        #expect(known.inQueue == "3 new commits" && known.tone == .new)
    }

    // The queue goes first, then the files.
    @Test func theCodeKeepsItsWidth() {
        #expect(room(.code, 1280) == Self.all)
        #expect(room(.code, 1100) == PanelRoom(list: false, files: true, notes: false))
        #expect(room(.code, 800) == Self.none)
        #expect(room(.codeSideBySide, 1280) == Self.none)
        #expect(room(.codeSideBySide, 1300) == PanelRoom(list: false, files: true, notes: false))
        #expect(room(.codeSideBySide, 1800) == Self.all)
        #expect(room(.other, 900) == Self.all)
    }

    @Test func notesPushTheQueueAway() {
        let wants = PanelRoom(list: true, files: true, notes: true)
        #expect(room(.other, 1280, wants: wants) == wants)
        #expect(room(.other, 1100, wants: wants).list == false)
        #expect(room(.code, 1280, wants: wants).list == false)
    }

    @Test func whatYouAskForStays() {
        let pinned = PanelRoom(list: true, files: false, notes: false)
        #expect(room(.codeSideBySide, 1280, pinned: pinned) == pinned)
        let wants = PanelRoom(list: true, files: true, notes: true)
        let reading = room(.code, 1800, wants: wants, reading: true)
        #expect(reading == Self.none)
    }
}
