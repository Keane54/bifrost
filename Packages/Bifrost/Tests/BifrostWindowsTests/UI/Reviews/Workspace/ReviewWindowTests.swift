import AppKit
import BifrostReviews
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostWindows

// The review window (docs/behaviour/review-window.md): its keys, what Cmd+W closes, and what never
// moves. No window of these tests ever shows.
@Suite("review window", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ReviewWindowTests {
    private final class Counts {
        var closed = 0
        var sheets = 0
    }

    // MARK: - What never moves

    // A poll brings a new pull request to the top, takes one out and changes the time.
    @Test func aPollMovesNeitherFocusNorScrollNorSelection() async throws {
        let workspace = try Workspace(rows: 40)
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(3))
        let code = try #require(review.code)
        let line = try #require(code.inSight().first { $0.row.id.hasPrefix("line:") }?.row.id)
        let index = try #require(code.rows.firstIndex { $0.id == line })
        code.table.selectRowIndexes([index], byExtendingSelection: false)
        #expect(review.window.makeFirstResponder(code.table))
        for table in [code, review.listTable] {
            table.contentView.scroll(to: NSPoint(x: 0, y: 700))
            table.reflectScrolledClipView(table.contentView)
        }
        await review.settle { review.listTable.selection == ["owner/repo#3"] }
        let codeTop = code.contentView.bounds.minY
        let first = try #require(review.listTable.inSight().first)
        let list = review.listTable

        workspace.source.list = ReviewList(
            phase: .on, queue: try Workspace.queue([99] + Array(1...39)),
            lastPoll: Workspace.now.addingTimeInterval(60))
        await review.settle { list.rows.contains { $0.id == "owner/repo#99" } }

        #expect(review.window.firstResponder === code.table)
        #expect(review.code === code && code.contentView.bounds.minY == codeTop)
        #expect(code.selection == [line])
        let now = try #require(list.inSight().first)
        #expect(now.row.id == first.row.id && abs(now.height - first.height) < 1)
        #expect(list.selection == ["owner/repo#3"] && workspace.page.pr?.number == 3)
    }

    // MARK: - The keys

    @Test func theLettersAreTheWindows() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        try review.press("]")
        #expect(workspace.page.pr?.number == 1)
        try review.press("2")
        #expect(workspace.page.section == .files)
        try review.press("f")
        #expect(review.split.content.files.listItem.isCollapsed)
        try review.press("3")
        #expect(workspace.page.section == .checks)
        try review.press("1")
        #expect(workspace.page.section == .overview)
        try review.press("q")
        #expect(review.split.listItem.isCollapsed)
        try review.press("p")
        #expect(!review.split.notesItem.isCollapsed)
        // Holding a panel's key down doesn't make it flicker.
        try review.press("p", isRepeat: true)
        #expect(!review.split.notesItem.isCollapsed)
        // It brings the list back, as there's nothing to type in otherwise.
        try review.press("/")
        #expect(!review.split.listItem.isCollapsed)
        #expect(review.split.list.search.currentEditor() != nil)
        // Now they're only text.
        try review.press("q")
        try review.press("2")
        #expect(!review.split.listItem.isCollapsed && workspace.page.section == .overview)
    }

    @Test func aLetterWithCommandOrControlIsNotAWindowKey() throws {
        for mods in [[.meta], [.ctrl], [.shift], [.alt]] as [Set<USKeyboard.Mod>] {
            let event = try #require(
                USKeyboard.keyEvent(
                    down: true, id: "q", mods: mods, isRepeat: false, window: NSWindow()))
            let key = try #require(KeyEvent(event, isComposing: false))
            #expect(ReviewCommand.of(key) == nil)
        }
    }

    @Test func commandWClosesTheSheetAndThenTheWindow() throws {
        let workspace = try Workspace()
        let review = workspace.window()
        let counts = Counts()
        review.onClose = { counts.closed += 1 }
        review.closeSheet = { _ in counts.sheets += 1 }
        try review.press("/", [.shift])
        #expect(review.sheet != nil && review.menuState.hasSheet)
        // Nothing under the sheet moves.
        try review.press("q")
        #expect(!review.split.listItem.isCollapsed)
        #expect(review.run(.closePanel))
        #expect(review.sheet == nil && counts.sheets == 1 && counts.closed == 0)
        #expect(review.run(.closePanel))
        #expect(counts.closed == 1)
    }

    // MARK: - The panels

    @Test func codeOnlyBringsBackWhatWasOpen() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        try review.press("p")
        try review.press("f")
        try review.press(".")
        #expect(split.listItem.isCollapsed && split.notesItem.isCollapsed && split.isCodeOnly)
        try review.press("Escape")
        #expect(!split.listItem.isCollapsed && !split.notesItem.isCollapsed && !split.isCodeOnly)
        #expect(split.content.files.listItem.isCollapsed)
        // Another view has no code to be alone with.
        try review.press(".")
        try review.press("1")
        #expect(!split.isCodeOnly && !split.listItem.isCollapsed)
    }

    @Test func aPanelThatGoesGivesTheFocusBack() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        #expect(review.window.makeFirstResponder(review.listTable.table))
        try review.press("q")
        #expect(review.window.firstResponder === review.code?.table)
        // One without the focus leaves it alone.
        try review.press("f")
        #expect(review.window.firstResponder === review.code?.table)
    }

    // MARK: - The menu

    @Test func theMenuKnowsWhatCanAct() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        #expect(!review.menuState.can(.files) && !review.menuState.can(.codeOnly))
        await review.openFiles(try Workspace.key(1))
        #expect(review.menuState.can(.codeOnly) && review.menuState.on.contains(.files))
        #expect(review.menuState.on.isSuperset(of: [.pullRequests, .fileList]))
        #expect(!review.menuState.on.contains(.notes))
        #expect(review.window.title == "Change 1" && review.window.subtitle == "repo #1")
        workspace.source.list.isRefreshing = true
        #expect(!review.menuState.can(.refresh))
    }

    @Test func theMenuOfARowHasWhatCanActNow() throws {
        let workspace = try Workspace()
        var row = try Workspace.row(1)
        #expect(PRRowMenu.menu(row, links: workspace.links).items.count == 2)
        row.actions = [.review, .snooze]
        let menu = PRRowMenu.menu(row, links: workspace.links)
        #expect(menu.items.last?.title == "Snooze")
        menu.performActionForItem(at: menu.items.count - 1)
        #expect(workspace.commands == [.pause(row.id)])
    }

    // MARK: - Pictures

    // With BIFROST_PICTURES=1 the test saves what the window looks like to .build/pictures, for a
    // person to look at. A picture isn't compared, as macOS draws most of it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        // Taking a picture takes the view out of its window, so each has a window of its own.
        for section in ReviewSection.allCases { try await picture(section) }
    }

    private func picture(_ section: ReviewSection) async throws {
        let workspace = try Workspace(rows: 6)
        workspace.linesOfAFile = 6
        workspace.unloadable = ["Sources/File1.swift"]
        let load = workspace.links.diff
        // The last one never comes.
        workspace.links.diff = { file, comparison in
            if file.path.hasSuffix("2.swift") { try await Task.sleep(for: .seconds(600)) }
            return try await load(file, comparison)
        }
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1), try Workspace.row(2), try Workspace.row(3, .readyToMerge),
            try Workspace.row(4, .waiting), try Workspace.row(5, .reviewed),
            try Workspace.row(6, .closed),
        ])
        let review = workspace.window()
        defer { review.window.close() }
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = section
        await review.settle { review.split.content.section == section }
        if section == .files {
            await review.settle { !workspace.page.unloaded.isEmpty }
            await review.settle {
                review.code?.rows.contains { $0.id.hasPrefix("line:") } == true
            }
        }
        try save(review, section.title.lowercased())
    }

    private func save(_ review: ReviewWindow, _ name: String) throws {
        review.window.layoutIfNeeded()
        let image = try #require(
            Snapshot.image(of: review.split.view, background: .windowBackgroundColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }
}
