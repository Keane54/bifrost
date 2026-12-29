import AppKit
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI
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
        // Find goes to a line, and that's where the caret is then.
        let line = LinePlace(path: "Sources/File0.swift", side: .right, line: 60)
        workspace.matches = [LineMatch(at: line, columns: 0..<3)]
        let files = workspace.page.files
        files.finder.open()
        files.finder.search("let")
        files.finder.nextMatch(1)
        await review.settle { code.caret == line }
        files.finder.close()
        #expect(review.window.makeFirstResponder(code.code))
        for view in [code, review.listTable] as [NSScrollView] {
            view.contentView.scroll(to: NSPoint(x: 0, y: 700))
            view.reflectScrolledClipView(view.contentView)
        }
        await review.settle { review.listTable.selection == ["owner/repo#3"] }
        let codeTop = code.contentView.bounds.minY
        let first = try #require(review.listTable.inSight().first)
        let list = review.listTable

        workspace.source.list = ReviewList(
            phase: .on, queue: try Workspace.queue([99] + Array(1...39)),
            lastPoll: Workspace.now.addingTimeInterval(60))
        await review.settle { list.rows.contains { $0.id == "owner/repo#99" } }

        #expect(review.window.firstResponder === code.code)
        #expect(review.code === code && code.contentView.bounds.minY == codeTop)
        expectEqual(code.caret, line)
        let now = try #require(list.inSight().first)
        #expect(now.row.id == first.row.id && abs(now.height - first.height) < 1)
        #expect(list.selection == ["owner/repo#3"] && workspace.page.pr?.number == 3)
    }

    // A comparison that goes up behind another view hasn't been seen by anybody.
    @Test func whatGoesUpBehindAnotherViewWasNotSeen() async throws {
        let workspace = try Workspace()
        let gate = TestSignal()
        let compare = workspace.links.compare
        workspace.links.compare = { now, scope in
            _ = await gate.value(within: testWaitLimit)
            return try await compare(now, scope)
        }
        let review = workspace.window()
        defer { review.window.close() }
        try review.press("3")
        try review.press("1")
        await review.settle { review.split.content.section == .overview }
        gate.send()
        await workspace.page.files.loading?.value
        for _ in 0..<20 {
            review.window.layoutIfNeeded()
            await Task.yield()
        }
        #expect(workspace.page.files.changes == .shown && workspace.page.comparisonShown == nil)
        try review.press("3")
        await review.settle { workspace.page.comparisonShown != nil }
    }

    // MARK: - The keys

    @Test func theLettersAreTheWindows() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        expectEqual(workspace.page.pr?.number, 1)
        try review.press("]")
        expectEqual(workspace.page.pr?.number, 2)
        try review.press("3")
        expectEqual(workspace.page.section, .files)
        try review.press("f")
        #expect(review.split.content.files.listItem.isCollapsed)
        try review.press("4")
        expectEqual(workspace.page.section, .checks)
        try review.press("1")
        expectEqual(workspace.page.section, .overview)
        try review.press("q")
        #expect(review.split.listItem.isCollapsed)
        // Only Files has the panel at the right, and what you chose there comes back with it.
        try review.press("p")
        #expect(review.split.notesItem.isCollapsed && !review.menuState.can(.notes))
        for key in ["3", "p"] { try review.press(key) }
        #expect(!review.split.notesItem.isCollapsed && workspace.page.showsPanel)
        // Holding a panel's key down doesn't make it flicker.
        try review.press("p", isRepeat: true)
        #expect(!review.split.notesItem.isCollapsed)
        for key in ["2", "4", "1"] {
            try review.press(key)
            #expect(review.split.notesItem.isCollapsed, "\(key)")
        }
        try review.press("3")
        #expect(!review.split.notesItem.isCollapsed)
        try review.press("1")
        // It brings the list back, as there's nothing to type in otherwise.
        try review.press("/")
        #expect(!review.split.listItem.isCollapsed)
        #expect(review.split.list.search.field.currentEditor() != nil)
        // Now they're only text.
        try review.press("q")
        try review.press("3")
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
        expectEqual(counts.closed, 1)
    }

    // Its page would otherwise go on with the draft that the next window shows.
    @Test func aClosedWindowLetsGoOfItsPage() async throws {
        weak var page: ReviewPage?
        weak var split: ReviewSplit?
        do {
            let workspace = try Workspace()
            let review = workspace.window()
            await review.openFiles(try Workspace.key(1))
            (page, split) = (workspace.page, review.split)
            #expect(page != nil && split != nil)
            review.window.close()
        }
        await waitUntil { page == nil && split == nil }
    }

    // You can still click in the Reviews panel while a sheet is up. Submit must never list one pull
    // request's comments and send another one's.
    @Test func anotherPullRequestClosesTheSheet() throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        var closed = 0
        review.closeSheet = { _ in closed += 1 }
        let (first, second) = (try Workspace.key(1), try Workspace.key(2))
        review.show(first, at: .findings)
        try review.press("/", [.shift])
        review.show(first, at: .findings)
        #expect(review.sheet != nil && closed == 0)
        review.show(second, at: .findings)
        #expect(review.sheet == nil && closed == 1 && workspace.page.pr == second)
        try review.press("/", [.shift])
        review.show(first)
        #expect(review.sheet == nil && closed == 2 && workspace.page.pr == first)
    }

    // macOS puts it in the search, and the 2 you press would be typed there.
    @Test func aNewWindowHasTheKeysItself() throws {
        let review = try Workspace().window { window in
            let split = window.contentViewController as? ReviewSplit
            window.makeFirstResponder(split?.list.search.field)
        }
        defer { review.window.close() }
        #expect(review.window.firstResponder === review.window)
        // Later it stays where you had it.
        #expect(review.window.makeFirstResponder(review.listTable.table))
        review.present = { _, _ in }
        review.show()
        #expect(review.window.firstResponder === review.listTable.table)
    }

    @Test func theFocusIsInTheCodeWheneverItShows() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        func isInCode() -> Bool {
            review.code != nil && review.window.firstResponder === review.code?.code
        }
        try review.press("3")
        await review.settle(isInCode)
        try review.press("1")
        await review.settle { review.window.firstResponder === review.window }
        try review.press("3")
        await review.settle(isInCode)
        let first = review.code
        // The next one starts at Overview.
        try review.press("]")
        await review.settle { review.window.firstResponder === review.window }
        try review.press("3")
        await review.settle { review.code !== first && isInCode() }
        // A focus in a list stays there.
        #expect(review.window.makeFirstResponder(review.listTable.table))
        try review.press("1")
        try review.press("3")
        await review.settle { review.split.content.section == .files }
        #expect(review.window.firstResponder === review.listTable.table)
    }

    // The marked row of each list is one you can see, wherever you go with the keys.
    @Test func theListsFollowYou() async throws {
        let workspace = try Workspace(rows: 60)
        workspace.files = 80
        workspace.linesOfAFile = 3
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(50))
        func shows(_ id: String, in table: RowTable) -> Bool {
            table.inSight().contains { $0.row.id == id }
        }
        await review.settle { shows("owner/repo#50", in: review.listTable) }
        let last = "Sources/File9.swift"
        workspace.page.files.go(to: "Sources/File79.swift")
        let list = review.split.content.files.list.list
        await review.settle { shows("Sources/File79.swift", in: list) }
        workspace.page.files.go(to: last)
        await review.settle { shows(last, in: list) }
        // A poll leaves a list where you've scrolled it.
        review.listTable.contentView.scroll(to: .zero)
        review.listTable.reflectScrolledClipView(review.listTable.contentView)
        workspace.source.list.queue = try Workspace.queue(1...61)
        await review.settle { review.listTable.rows.contains { $0.id == "owner/repo#61" } }
        expectEqual(review.listTable.contentView.bounds.minY, 0)
    }

    // MARK: - The panels

    @Test func codeOnlyBringsBackWhatWasOpen() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        // It's wide enough for all three.
        review.window.setContentSize(NSSize(width: 1800, height: 800))
        let split = review.split
        let files = split.content.files.listItem
        func open() -> [Bool] {
            [split.listItem, files, split.notesItem].map { !$0.isCollapsed }
        }
        try review.press("p")
        expectEqual(open(), [true, true, true])
        try review.press(".")
        #expect(open() == [false, false, false] && workspace.page.showsOnlyCode)
        try review.press("Escape")
        #expect(open() == [true, true, true] && !workspace.page.showsOnlyCode)
        // One you'd closed stays closed, and the button is the same as the key.
        try review.press("f")
        workspace.page.toggleOnlyCode()
        expectEqual(open(), [false, false, false])
        // Another file keeps it on.
        try review.press("j")
        #expect(open() == [false, false, false] && split.isCodeOnly)
        workspace.page.toggleOnlyCode()
        expectEqual(open(), [true, false, true])
        // Another view has no code to be alone with, and another pull request starts at one.
        for away in ["1", "]"] {
            for key in ["3", ".", away] { try review.press(key) }
            #expect(open() == [true, false, false] && !split.isCodeOnly, "\(away)")
            try review.press("3")
            expectEqual(open(), [true, false, true])
        }
    }

    // The one you ask for is there, and the others are as they were before.
    @Test func aListsOwnKeyEndsCodeOnly() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        let files = split.content.files.listItem
        for key in ["q", ".", "f"] { try review.press(key) }
        #expect(!split.isCodeOnly && split.listItem.isCollapsed && !files.isCollapsed)
        for key in ["f", ".", "q"] { try review.press(key) }
        #expect(!split.isCodeOnly && !split.listItem.isCollapsed && files.isCollapsed)
    }

    @Test func escapeClosesWhatIsOpenBeforeCodeOnlyEnds() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        try review.press(".")
        workspace.page.files.finder.open()
        review.window.makeFirstResponder(review.code?.code)
        try review.press("Escape")
        #expect(workspace.page.files.finder.find == nil && review.split.isCodeOnly)
        try review.press("Escape")
        #expect(!review.split.isCodeOnly && !review.split.listItem.isCollapsed)
    }

    // What macOS writes down at a close or a quit is what you'd chosen.
    @Test func codeOnlyIsNotRemembered() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        for key in ["f", "."] { try review.press(key) }
        #expect(split.listItem.isCollapsed)
        split.restore()
        #expect(!split.listItem.isCollapsed && split.content.files.listItem.isCollapsed)
        #expect(split.notesItem.isCollapsed)
    }

    // Nothing but its own key brings back a panel you've closed.
    @Test func aClosedPanelStaysClosed() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        func areClosed() -> Bool {
            review.window.layoutIfNeeded()
            return split.listItem.isCollapsed && split.content.files.listItem.isCollapsed
                && split.notesItem.isCollapsed
        }
        for key in ["q", "f"] { try review.press(key) }
        #expect(areClosed())
        // Another file, layout, view and pull request, reading and the table.
        let around = ["1", "3", "2", "4", "3", "]", "[", "3", "0", "Escape"]
        for key in ["j", "k", "u", "u", ".", "."] + around {
            try review.press(key)
            #expect(areClosed(), "after \(key)")
        }
        // Wide, where the lists have another width, and narrow again.
        for width in [1800.0, 1280, 900, 1280, 1800] {
            review.window.setContentSize(NSSize(width: width, height: 800))
            #expect(areClosed(), "at \(width)")
        }
        for key in ["q", "f"] { try review.press(key) }
        #expect(!split.listItem.isCollapsed && !split.content.files.listItem.isCollapsed)
    }

    // Asking for one only keeps it beside two columns when it was away for them.
    @Test func aListYouOpenedStillMakesRoom() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        for key in ["q", "q", "f", "f", "u"] { try review.press(key) }
        #expect(split.listItem.isCollapsed && split.content.files.listItem.isCollapsed)
        // The one you ask for now is back after reading too.
        try review.press("q")
        try review.press(".")
        #expect(split.listItem.isCollapsed)
        try review.press(".")
        #expect(!split.listItem.isCollapsed && split.content.files.listItem.isCollapsed)
    }

    // The lists have the widths of the design, one for each size, and one you've dragged stays.
    @Test func theListsOpenAtTheirWidths() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        let files = split.content.files
        func widths() -> [Double] {
            review.window.layoutIfNeeded()
            return [split.list.view, files.list.view].map { Double($0.frame.width) }
        }
        expectEqual(widths(), [320, 248])
        review.window.setContentSize(NSSize(width: 1800, height: 1100))
        expectEqual(widths(), [352, 272])
        split.splitView.setPosition(300, ofDividerAt: 0)
        expectEqual(widths(), [300, 272])
        review.window.setContentSize(NSSize(width: 1280, height: 800))
        expectEqual(widths(), [300, 248])
        // One that had to go comes back as it was.
        review.window.setContentSize(NSSize(width: 900, height: 800))
        review.window.layoutIfNeeded()
        #expect(split.listItem.isCollapsed)
        review.window.setContentSize(NSSize(width: 1280, height: 800))
        #expect(!split.listItem.isCollapsed && widths() == [300, 248])
    }

    // On a laptop, two columns of code take the whole width, and it all comes back with one.
    @Test func sideBySideTakesTheRoomOfTheLists() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let split = review.split
        let files = split.content.files.listItem
        #expect(!split.listItem.isCollapsed && !files.isCollapsed)
        try review.press("u")
        #expect(split.listItem.isCollapsed && files.isCollapsed && !split.isCodeOnly)
        // You can still ask for one of them.
        try review.press("q")
        #expect(!split.listItem.isCollapsed && files.isCollapsed)
        try review.press("u")
        #expect(!split.listItem.isCollapsed && !files.isCollapsed)
    }

    @Test func theTableTakesTheWindowAndReturnOpens() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        let all = review.split.main.all
        try review.press("0")
        #expect(workspace.page.showsTable && !all.view.isHidden)
        #expect(review.split.listItem.isCollapsed)
        #expect(review.window.firstResponder === all.list.table)
        #expect(all.list.rows.contains { $0.id == "owner/repo#2" })
        // The arrow keys only go there.
        try review.press("ArrowDown")
        #expect(workspace.page.pr?.number == 1 && all.list.selection == ["owner/repo#2"])
        // Nor does Return open one you've folded away.
        let group = try #require(workspace.page.queue.rows.first?.group)
        workspace.page.fold(group)
        try review.press("Enter")
        #expect(workspace.page.pr?.number == 1 && workspace.page.showsTable)
        workspace.page.fold(group)
        // Nothing acts on the first one, which is behind it.
        for command in [ReviewCommand.submit, .requestReview, .updateBranch, .openOnGitHub] {
            #expect(!review.menuState.can(command))
        }
        try review.press("Enter")
        await review.settle { all.view.isHidden }
        #expect(workspace.page.pr?.number == 2 && !review.split.listItem.isCollapsed)
        try review.press("0")
        try review.press("Escape")
        #expect(!workspace.page.showsTable && workspace.page.pr?.number == 2)
    }

    @Test func aPanelThatGoesGivesTheFocusBack() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        #expect(review.window.makeFirstResponder(review.listTable.table))
        try review.press("q")
        #expect(review.window.firstResponder === review.code?.code)
        // One without the focus leaves it alone.
        try review.press("f")
        #expect(review.window.firstResponder === review.code?.code)
    }

    // The same two keys go through the conversations in Overview and through the files in Files,
    // and the menu says which.
    @Test func theKeysOfTheConversations() async throws {
        let workspace = try Workspace()
        workspace.talk.threads = try ["T1", "T2"].map { id in
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID(id)), resolved: false, path: "Sources/File1.swift",
                    line: 3,
                    comments: [
                        PRComment(
                            id: try #require(NodeID("C\(id)")), databaseID: 1,
                            author: Author(login: "user-b", isBot: false, association: .member),
                            body: "Why?", createdAt: Workspace.now)
                    ]), isOutdated: false, diffHunk: "@@ -1 +3 @@\n+a", viewerCanReply: true)
        }
        let review = workspace.window()
        defer { review.window.close() }
        let page = workspace.page
        #expect(!review.menuState.can(.nextFile))
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        #expect(!review.menuState.can(.nextFile))
        try review.press("2")
        #expect(review.menuState.can(.nextFile) && !review.menuState.can(.nextChange))
        expectEqual(review.menuState.title(.nextFile), "Next Conversation")
        try review.press("j")
        try review.press("j")
        expectEqual(page.talkFolds.current?.text, "T1")
        try review.press("k")
        #expect(page.talkFolds.current?.text == "T2" && page.section == .feedback)
        await review.openFiles(try Workspace.key(1))
        try review.press("j")
        expectEqual(page.files.current, "Sources/File1.swift")
        expectEqual(page.talkFolds.current?.text, "T2")
        expectEqual(review.menuState.title(.nextFile), "Next File")
    }

    // MARK: - Files

    @Test func theKeysOfFiles() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let review = workspace.window()
        defer { review.window.close() }
        // They're about files, so nothing happens in Overview.
        try review.press("v")
        #expect(workspace.review.viewed.isEmpty)
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        try review.press("v")
        expectEqual(files.rows.rows.map(\.viewed), [.yes, .no, .no])
        expectEqual(files.current, "Sources/File1.swift")
        try review.press("v", [.shift])
        #expect(files.rows.rows[1].viewed == .yes && files.current == "Sources/File1.swift")
        #expect(review.menuState.on.contains(.toggleViewed))
        try review.press("j")
        try review.press("j")
        expectEqual(files.current, "Sources/File2.swift")
        try review.press("k")
        expectEqual(files.current, "Sources/File1.swift")
        try review.press("h")
        expectEqual(files.rows.rows.map(\.path), ["Sources/File2.swift"])
        try review.press("u")
        #expect(files.choices.sideBySide && review.menuState.on.contains(.sideBySide))
        #expect(files.isSince)
        try review.press("s")
        await files.loading?.value
        #expect(!files.isSince && !review.menuState.on.contains(.sinceReview))
    }

    // From the list to the end of a file, into the next one and back, all with the keys. V and the
    // list go by the file you're reading, also when the caret was left in another one.
    @Test func aReviewWithoutTheMouse() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        await review.settle { review.code?.hasLines == true }
        let code = try #require(review.code)
        await review.settle { files.reading.caret?.line == 1 }
        for _ in 0..<119 { try review.press("ArrowDown", isRepeat: true) }
        #expect(code.selection.caret?.line == 120 && code.isCaretInSight)
        expectEqual(files.current, "Sources/File0.swift")
        try review.press("ArrowDown")
        await review.settle { files.current == "Sources/File1.swift" }
        try review.press("ArrowUp")
        await review.settle { files.current == "Sources/File0.swift" }
        // Two files on without the caret: it goes along to where V then counts.
        try review.press("j")
        try review.press("j")
        await review.settle { files.reading.caret?.path == "Sources/File2.swift" }
        // Scrolled back by hand, V is about the file that's there and not the one with the caret.
        code.contentView.scroll(to: .zero)
        code.reflectScrolledClipView(code.contentView)
        await review.settle { files.current == "Sources/File0.swift" }
        #expect(files.reading.currentLine == nil)
        expectEqual(code.selection.caret?.path, "Sources/File2.swift")
        try review.press("v")
        expectEqual(files.rows.rows.map(\.viewed), [.yes, .no, .no])
        // And on it goes in the next one, once the code has heard of it.
        let next = "Sources/File1.swift"
        await review.settle { files.reading.caret == LinePlace(path: next, side: .right, line: 1) }
        try review.press("ArrowDown")
        await review.settle { files.reading.caret == LinePlace(path: next, side: .right, line: 2) }
    }

    // A folded file has the caret as well, so once it's open a key about a line can't be about the
    // one you came from.
    @Test func aFileYouOpenHasTheCurrentLine() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        await review.settle { files.reading.currentLine?.path == "Sources/File0.swift" }
        let next = "Sources/File1.swift"
        files.fold(next)
        try review.press("j")
        await review.settle {
            files.reading.caret?.path == next && files.reading.currentLine == nil
        }
        files.fold(next)
        await review.settle {
            files.reading.currentLine == FindingPlace(path: next, line: 1, side: .right)
        }
    }

    // A push loads every file again, and you're still at your line.
    @Test func aPushLeavesYouAtYourLine() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        let code = try #require(review.code)
        await review.settle { files.reading.caret?.line == 1 }
        for _ in 0..<60 { try review.press("ArrowDown", isRepeat: true) }
        await review.settle { files.reading.caret?.line == 61 }
        let (top, line) = (code.top, files.reading.currentLine)
        #expect(top > 0)
        var next = try #require(files.comparison)
        next.bases = FullBases(
            head: try #require(CommitID(String(repeating: "c", count: 40))), tip: next.bases.tip,
            base: next.bases.base)
        files.show(next)
        #expect(files.reading.caret == nil && files.current == "Sources/File0.swift")
        await review.settle { files.reading.currentLine != nil }
        #expect(files.reading.currentLine == line && code.top == top)
    }

    // Find takes the focus, its letters are text, and Esc gives the focus to the code.
    @Test func findIsATextBox() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        #expect(!review.menuState.can(.find))
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        #expect(review.run(.review(.find)))
        await review.settle { review.window.firstResponder is NSTextView }
        try review.press("v")
        await review.settle { files.finder.find?.text == "v" }
        expectEqual(files.rows.toView.files, 3)
        try review.press("Escape")
        await review.settle { files.finder.find == nil }
        await review.settle { review.window.firstResponder === review.code?.code }
    }

    @Test func commandZTakesBackAMark() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        try review.press("v", [.shift])
        expectEqual(workspace.page.files.rows.toView.files, 2)
        #expect(try review.pressInMenu("z", [.meta]))
        expectEqual(workspace.page.files.rows.toView.files, 3)
    }

    // The same key takes a note out of the summary again, but not once you've written on in it.
    @Test func commandZLeavesASummaryYouChanged() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let notes = workspace.page.notes
        notes.writeOnAll()
        let id = try #require(notes.all.first?.id)
        notes.type(id, "Do not merge")
        notes.addToSummary(id)
        expectEqual(workspace.review.draft.summary, "Do not merge")
        let code = try #require(review.code)
        #expect(review.window.makeFirstResponder(code.code))
        #expect(try review.pressInMenu("z", [.meta]))
        #expect(workspace.review.draft.summary.isEmpty)
        expectEqual(workspace.review.notes.map(\.text), ["Do not merge"])

        notes.addToSummary(id)
        workspace.review.draft.summary += " until the migration has completed."
        #expect(try review.pressInMenu("z", [.meta]))
        expectEqual(
            workspace.review.draft.summary, "Do not merge until the migration has completed.")
        #expect(workspace.review.notes.isEmpty)
    }

    // MARK: - Writing

    // C opens a box with the focus in it, its letters are text, and Cmd+Return and Esc give the
    // focus back to the code.
    @Test func aCommentWithoutTheMouse() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let (files, writing) = (workspace.page.files, workspace.page.writing)
        await review.settle { files.reading.currentLine?.line == 1 }
        let code = try #require(review.code)
        try review.press("c")
        // It isn't there yet, and this letter is no key of the window.
        try review.press("v")
        expectEqual(files.rows.toView.files, 3)
        await review.settle { review.window.firstResponder is WritingTextView }
        let box = try #require(review.window.firstResponder as? WritingTextView)
        await review.settle { writing.focus == nil }
        for letter in ["v", "q", "j"] { try review.press(letter) }
        #expect(box.string == "vqj" && workspace.review.draft.comments.map(\.text) == ["vqj"])
        #expect(files.rows.toView.files == 3 && files.current == "Sources/File0.swift")
        #expect(!review.split.listItem.isCollapsed)
        // From the code C goes back into it.
        #expect(review.window.makeFirstResponder(code.code))
        try review.press("c")
        await review.settle { review.window.firstResponder === box && writing.focus == nil }
        expectEqual(workspace.review.draft.comments.map(\.text), ["vqj"])
        // Its undo is its own.
        #expect(box.undoManager !== files.undo)
        try review.press("Escape")
        await review.settle { review.window.firstResponder === code.code }
        expectEqual(workspace.review.draft.comments.first?.finished, false)
        // The same one again, and now it's finished.
        try review.press("c")
        await review.settle { review.window.firstResponder is WritingTextView }
        let again = try #require(review.window.firstResponder as? WritingTextView)
        expectEqual(again.string, "vqj")
        let enter = try #require(
            USKeyboard.keyEvent(
                down: true, id: "Enter", mods: [.meta], isRepeat: false, window: review.window))
        #expect(again.performKeyEquivalent(with: enter))
        await review.settle { review.window.firstResponder === code.code }
        expectEqual(workspace.review.draft.comments.map(\.finished), [true])
        expectEqual(workspace.review.draft.comments.map(\.text), ["vqj"])
    }

    // N does the same for a private note, and P has it in the panel at the right.
    @Test func aNoteWithoutTheMouse() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        await review.settle { files.reading.currentLine?.line == 1 }
        let code = try #require(review.code)
        try review.press("n")
        await review.settle { review.window.firstResponder is WritingTextView }
        await review.settle { workspace.page.writing.focus == nil }
        for letter in ["n", "p"] { try review.press(letter) }
        expectEqual(workspace.review.notes.map(\.text), ["np"])
        #expect(workspace.review.draft == ReviewDraft() && review.split.notesItem.isCollapsed)
        try review.press("Escape")
        await review.settle { review.window.firstResponder === code.code }
        expectEqual(workspace.review.notes.map(\.text), ["np"])
        // From the panel it's the same note, and its box there takes the focus.
        try review.press("p")
        #expect(!review.split.notesItem.isCollapsed)
        workspace.page.panelTab = .mine
        let id = try #require(workspace.review.notes.first?.id)
        workspace.page.notes.edit(id, in: .panel)
        await review.settle { review.window.firstResponder is WritingTextView }
        try review.press("Escape")
        await review.settle { review.window.firstResponder === code.code }
        #expect(!workspace.page.notes.isOpen(id, in: .panel))
    }

    // Overview keeps its box of the same comment behind the code. What that one is given isn't
    // something you typed, however old it is, and what you type in either is in both.
    @Test func aBoxNeverTellsWhatItWasGiven() throws {
        UITestApp.prepare()
        var (draft, told) = ("one", [String]())
        let field = WritingField(
            text: { draft }, wantsFocus: { false }, label: "Comment",
            type: { told.append($0) }, finish: {}, close: {}, tookFocus: {})
        let keeper = field.makeCoordinator()
        let view = WritingTextView(usingTextLayoutManager: false)
        view.allowsUndo = true
        view.delegate = keeper
        draft = ""
        view.show("one")
        view.show(draft)
        #expect(view.string.isEmpty && told.isEmpty)
        view.insertText("two", replacementRange: NSRange(location: 0, length: 0))
        expectEqual(told, ["two"])
    }

    // Out of sight, the first press only takes you back.
    @Test func aKeyNeverActsOnALineYouCannotSee() async throws {
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        let files = workspace.page.files
        await review.settle { files.reading.currentLine?.line == 1 }
        let code = try #require(review.code)
        code.contentView.scroll(to: NSPoint(x: 0, y: 1500))
        code.reflectScrolledClipView(code.contentView)
        await review.settle { files.reading.currentLine == nil }
        try review.press("c")
        await review.settle { files.reading.currentLine?.line == 1 && code.isCaretInSight }
        #expect(workspace.review.draft.comments.isEmpty)
        try review.press("c")
        expectEqual(workspace.review.draft.comments.map(\.anchor.place.line), [1])
    }

    // Lets the workspace open the sheet, on drafts of its own. Nothing goes from it.
    private func submits(
        _ workspace: Workspace, _ github: FakeGitHub, in folder: TemporaryFolder
    ) async throws -> ReviewsStore {
        let store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        let submitter = Submitter(
            sends: false, sendsFixes: false,
            files: store.files, github: GitHubClient(access: github),
            writes: ReviewWrites(files: store.files, clock: ManualClock()), turns: PRTurns(),
            pause: {})
        workspace.links.saved = { store.files[$0] }
        workspace.links.type = { store.files.type($0, $1) }
        workspace.links.submission = {
            SubmitModel(pr: $0, facts: $1, look: $2, submitter: submitter, files: store.files)
        }
        return store
    }

    // The comparison can take minutes, and by then you may be reading or typing elsewhere.
    @Test(arguments: [false, true])
    func theSheetOnlyComesWhereYouWaitedForIt(_ goesOn: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let workspace = try Workspace()
        let gate = TestSignal()
        let compare = workspace.links.compare
        // Overview asks for it as well, as soon as it opens.
        workspace.links.compare = { now, scope in
            _ = await gate.value(within: testWaitLimit)
            return try await compare(now, scope)
        }
        let review = workspace.window()
        defer { review.window.close() }
        let store = try await submits(workspace, FakeGitHub(), in: folder)
        workspace.source.list.account = "viewer-a"
        review.run(.submit)
        await review.settle { workspace.page.section == .files }
        #expect(workspace.page.files.isLoading)
        // Another load takes the place of the one it waited for.
        workspace.page.files.load()
        if goesOn { review.run(.overview) }
        for _ in 0..<20 { await Task.yield() }
        #expect(review.sheet == nil)
        gate.send()
        await review.submitting?.value
        #expect(workspace.page.files.changes == .shown && (review.sheet == nil) == goesOn)
        expectEqual(workspace.page.section, goesOn ? .overview : .files)
        await store.close().value
    }

    // The sheet always goes by the comparison on the screen, and nothing goes from it yet.
    @Test func theDraftsButtonOpensTheSheet() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let github = FakeGitHub()
        let workspace = try Workspace()
        let review = workspace.window()
        defer { review.window.close() }
        expectEqual(review.menuState.title(.submit), "Submit (off in this version)")
        let store = try await submits(workspace, github, in: folder)
        await review.openFiles(try Workspace.key(1))
        #expect(!review.menuState.can(.submit))
        expectEqual(review.menuState.title(.submit), "Submit (waiting for your GitHub account)")
        expectEqual(workspace.page.submitHold, "Waiting for your GitHub account")
        // It comes with the first answer, often after the window has opened.
        workspace.source.list.account = "viewer-a"
        #expect(review.menuState.can(.submit) && workspace.page.submitHold == nil)
        workspace.page.writing.comment(
            on: FindingPlace(path: "Sources/File0.swift", line: 2, side: .right))
        let id = try #require(workspace.page.writing.draft.comments.first?.id)
        workspace.page.writing.type(id, "Use a set.")
        workspace.page.writing.finish(id)
        await review.settle {
            workspace.page.writing.submitTitle == "Submit review \u{00b7} 1 not sent"
        }
        workspace.page.writing.edit(ReviewWriting.summary)
        review.run(.submit)
        await review.submitting?.value
        let model = try #require(review.submission)
        #expect(!workspace.page.writing.isOpen(ReviewWriting.summary))
        #expect(review.sheet != nil && model.look?.bases == workspace.page.comparisonShown?.bases)
        model.choose(.comment)
        expectEqual(model.operations.count, 1)
        await model.act(click: UserClick())
        #expect(model.stop == .switchedOff && github.calls.isEmpty)
        // It only closes by itself once all of it is there.
        #expect(review.sheet != nil && review.run(.closePanel))
        #expect(review.sheet == nil && review.submission == nil)
        expectEqual(store.files[try Workspace.key(1)].draft.comments.map(\.text), ["Use a set."])
        await store.close().value
    }

    // MARK: - The menu

    @Test func theMenuKnowsWhatCanAct() async throws {
        let workspace = try Workspace()
        let all = workspace.source.list.queue
        workspace.source.list.queue = PRQueue()
        let review = workspace.window()
        defer { review.window.close() }
        #expect(!review.menuState.can(.files) && !review.menuState.can(.codeOnly))
        expectEqual(review.window.title, "PR Workspace")
        // The first one opens once there's a list.
        workspace.source.list.queue = all
        await review.settle { workspace.page.pr?.number == 1 }
        // Nothing here can open GitHub, and the menu says so.
        #expect(!review.menuState.can(.openOnGitHub))
        await review.openFiles(try Workspace.key(1))
        #expect(review.menuState.can(.codeOnly) && review.menuState.on.contains(.files))
        #expect(review.menuState.on.isSuperset(of: [.pullRequests, .fileList]))
        #expect(!review.menuState.on.contains(.notes))
        await review.settle { review.window.title == "PR Workspace - Change 1" }
        #expect(review.window.subtitle.isEmpty)
        workspace.source.list.isRefreshing = true
        #expect(!review.menuState.can(.refresh))
    }

    @Test func theMenuOfARowHasWhatCanActNow() throws {
        let workspace = try Workspace()
        var row = try Workspace.row(1)
        let short = PRRowMenu.menu(row, links: workspace.links, now: Workspace.now)
        expectEqual(short.items.map(\.isEnabled), [false, true])
        workspace.links.openOnGitHub = { _ in }
        row.actions = [.review, .snooze]
        let menu = PRRowMenu.menu(row, links: workspace.links, now: Workspace.now)
        #expect(menu.items[0].isEnabled)
        expectEqual(menu.items.last?.title.hasPrefix("Snooze until "), true)
        menu.performActionForItem(at: menu.items.count - 1)
        expectEqual(workspace.commands, [.pause(row.id)])
        // A build with no agent says so in place of an item that does nothing.
        workspace.links.readsOnly = true
        let inside = PRRowMenu.menu(row, links: workspace.links, now: Workspace.now)
        expectEqual(inside.items[3].title, "Review with Huginn (off in this version)")
        #expect(!inside.items[3].isEnabled && inside.items[4].isEnabled)
    }

    // MARK: - The Window menu

    private final class MenuTarget: NSObject, MainMenuTarget {
        func runMenuItem(_ sender: NSMenuItem) {}
    }

    // macOS keeps the list of open windows in the Window menu, also after the menu is built again.
    // The review window hides its title and is still one of them.
    @Test func theWindowMenuListsTheOpenWindows() throws {
        let model = MenuModel.make(appName: "Bifrost Dev", keys: .defaults)
        let review = try Workspace().window()
        defer { review.window.close() }
        #expect(!review.window.isExcludedFromWindowsMenu)
        for _ in 0..<2 {
            MainMenu.install(MainMenu.build(model, target: MenuTarget()))
            let window = try #require(NSApp.mainMenu?.item(withTitle: "Window")?.submenu)
            #expect(NSApp.windowsMenu === window)
        }
        // What macOS does by itself when a window comes up, which no test window does.
        NSApp.addWindowsItem(review.window, title: review.window.title, filename: false)
        defer { NSApp.removeWindowsItem(review.window) }
        expectEqual(NSApp.windowsMenu?.items.last?.title, "PR Workspace - Change 1")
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
        workspace.links.diff = { pr, file, comparison in
            if file.path.hasSuffix("2.swift") { try await Task.sleep(for: .seconds(600)) }
            return try await load(pr, file, comparison)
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
            await review.settle { !workspace.page.files.unloaded.isEmpty }
            await review.settle { review.code?.hasLines == true }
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
