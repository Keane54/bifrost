import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The list of an Overview as somebody uses it: what shows, what stays where it is while the pointer
// is over it, the clicks and the keys (docs/behaviour/overview.md).
@Suite("Overview rows", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewRowsTests {
    private static let now = TestWallClock().milliseconds
    private nonisolated static let sizes = [OverviewParts.narrow, OverviewParts.wide]

    // Two questions, a response, two that work and an idle one.
    private static let six = [
        overviewRow(1, "alpha", .testWorking(now: now)),
        overviewRow(2, "bravo", .testQuestion(now: now)),
        overviewRow(3, "charlie", .testFinished(now: now)), overviewRow(4, name: "delta"),
        overviewRow(5, "echo", .testApproval(now: now)),
        overviewRow(6, "foxtrot", .testLongTool(now: now)),
    ]
    private static let sixShown = [
        "# Needs attention", "echo", "bravo", "# New responses", "charlie", "# Working", "alpha",
        "foxtrot", "# Idle", "delta",
    ]

    // One of each kind of activity, over and over.
    private static func many(_ count: Int) -> [SessionRow] {
        let all = SessionActivity.testAll(now: now)
        return (0..<count).map { number in
            overviewRow(
                number, "session \(number)", all[number % all.count],
                cwd: "/work/demo/a-rather-long-name-for-a-project")
        }
    }

    // MARK: - What shows

    @Test(arguments: sizes)
    func eachSessionIsUnderItsHeading(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.six, size: size)
        expectEqual(p.shown, Self.sixShown)
        #expect(p.rows.empty.isHidden)
    }

    // Every row has its place, none is over another, and nothing is wider than the panel. What
    // asks for the user has two lines in a narrow one.
    @Test(arguments: [1, 10, 40], sizes)
    func anyNumberOfSessionsFits(_ count: Int, _ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.many(count), size: size)
        p.model.unfoldAll(OverviewParts.panelID)
        await p.settle()
        let names = p.shown.filter { !$0.hasPrefix("# ") }
        expectEqual(Set(names), Set((0..<count).map { "session \($0)" }))
        expectEqual(names.count, count)
        var bottom = 0.0
        for row in 0..<p.table.numberOfRows {
            let rect = p.table.rect(ofRow: row)
            #expect(rect.minY == bottom && rect.width <= size.width, "\(p.rows.entries[row])")
            bottom = rect.maxY
            guard case .spot(_, let group) = p.rows.entries[row] else { continue }
            let isTall = size.width < 560 && [.attention, .error, .newResponse].contains(group)
            expectEqual(rect.height, isTall ? 53 : 26)
        }
    }

    // needs and other: what the name and the words would take. Only in the last two are both too
    // long.
    @Test(arguments: [
        (needs: 60.0, other: 900.0, name: 100.0), (60, 120, 100), (60, 320, 80), (230, 120, 230),
        (230, 900, 230), (330, 70, 330), (390, 0, 390), (330, 900, 240), (390, 50, 350),
    ])
    func theNameTakesWhatItNeeds(_ one: (needs: Double, other: Double, name: Double)) {
        let layout = NameLayout(gap: 12, column: 100, share: 0.4)
        expectEqual(layout.name(one.needs, beside: one.other, room: 400), one.name)
        // A word that's never cut keeps its room.
        expectEqual(layout.name(390, beside: 300, unbroken: 200, room: 400), 200)
    }

    // The column is as wide as the longest project, and never more than a part of the row.
    @Test func theProjectsHaveTheRoomTheyNeed() async throws {
        let rows = OverviewPictures.quiet
        let p = try await OverviewParts(rows: rows, size: NSSize(width: 880, height: 600))
        let long = p.rows.shape(.idle).project
        #expect((130...150).contains(long), "\(long)")
        await p.apply(rows.filter { !$0.cwd.contains("checkout-api-refunds") })
        #expect(p.rows.shape(.idle).project < long)
        // While the pointer is over the list its columns stay as well.
        p.hover("Count the stock")
        let held = p.rows.shape(.idle).project
        await p.apply(rows)
        expectEqual(p.rows.shape(.idle).project, held)
        p.hover(nil)
        expectEqual(p.rows.shape(.idle).project, long)
        #expect(OverviewShape(list: 560, group: .idle, project: 400).project < 130)
    }

    // It's a button, so there's always a way on.
    @Test(arguments: sizes)
    func withoutASessionThereIsNewSession(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: [], size: size)
        #expect(!p.rows.empty.isHidden && p.shown.isEmpty)
        expectEqual(p.model.hintSubject(OverviewParts.panelID), .empty)
        await p.apply(Self.six)
        #expect(p.rows.empty.isHidden)
        expectEqual(p.shown, Self.sixShown)
    }

    // A list that hasn't loaded, as while a slow login shell answers, doesn't say there's nothing.
    @Test func aListThatStillLoadsIsNotEmpty() async throws {
        let p = try await OverviewParts(rows: [])
        p.sessions.read(from: FakeRowSource())
        await p.settle()
        expectEqual(p.model.hintSubject(OverviewParts.panelID), .none)
        expectEqual(p.rows.input?.listStarts, true)
    }

    // The error line has the reason of a failed update, or of a missing claude. A good update hides
    // it, and the rows stay all the while.
    @Test func theErrorLineShowsTheReasonOfTheSessionList() async throws {
        let p = try await OverviewParts(rows: Self.six)
        #expect(p.body.errorLine.isHidden)
        p.source.apply(rows: Self.six, error: .commandFailed(detail: "exit 1"))
        await waitUntil { !p.body.errorLine.isHidden }
        expectEqual(
            p.body.errorLine.label.stringValue,
            OverviewPanelState.failed(updatedAt: p.sessions.updatedAt))
        expectEqual(p.shown, Self.sixShown)
        p.body.layoutSubtreeIfNeeded()
        expectEqual(p.body.errorLine.frame.maxY, p.body.keyLine.frame.minY)
        expectEqual(p.body.rows.frame.maxY, p.body.errorLine.frame.minY)
        p.source.apply(rows: Self.six, error: nil)
        await waitUntil { p.body.errorLine.isHidden }
        p.sessions.claudeMissing()
        await waitUntil { !p.body.errorLine.isHidden }
        expectEqual(p.body.errorLine.label.stringValue, AgentListError.claudeNotFound.message)
    }

    // MARK: - Nothing moves under the pointer

    @Test(arguments: sizes)
    func nothingMovesWhileThePointerIsOverTheList(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.six, size: size)
        p.hover("foxtrot")
        let places = p.shown.compactMap { p.frame($0.replacing("# ", with: "")) }
        // One asks, one is done, one goes and one comes.
        var rows = Self.six
        rows[0] = overviewRow(1, "alpha", .testTwoQuestions(now: Self.now))
        rows[1] = overviewRow(2, "bravo", .testWorking(now: Self.now))
        rows[5] = overviewRow(6, "foxtrot", .testFinished(now: Self.now))
        rows.remove(at: 3)
        rows.append(overviewRow(7, "golf", .testError(now: Self.now)))
        await p.apply(rows)
        expectEqual(p.shown, Self.sixShown)
        expectEqual(p.shown.compactMap { p.frame($0.replacing("# ", with: "")) }, places)
        // They say what they do now, also the one that asks.
        expectEqual(p.line("alpha")?.state, "2 questions")
        #expect(p.line("bravo")?.state == nil)
        p.hover(nil)
        await p.settle()
        expectEqual(
            p.shown,
            [
                "# Needs attention", "echo", "alpha", "# Errors", "golf", "# New responses",
                "charlie", "foxtrot", "# Working", "bravo",
            ])
    }

    // Somebody who uses a key knows where they are, so the list is up to date for it.
    @Test func aKeyShowsWhatIsNew() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.rows.focus()
        p.hover("delta")
        await p.apply(Array(Self.six.dropLast()))
        #expect(p.shown.contains("foxtrot"))
        p.send("ArrowDown")
        await p.settle()
        #expect(!p.shown.contains("foxtrot"))
        // And it stays from there on, once the pointer moves again.
        p.hover("delta")
        await p.apply(Self.six)
        #expect(!p.shown.contains("foxtrot"))
        // A pointer that's left behind in the list doesn't keep it as it is.
        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification, object: NSApp)
        expectEqual(p.shown, Self.sixShown)
    }

    // Whoever reads further down keeps their place when a question arrives above it.
    @Test func whatArrivesDoesNotScrollTheRows() async throws {
        let rows = (0..<40).map {
            overviewRow($0, "row \($0 + 10)", .testWorking(now: Self.now))
        }
        let p = try await OverviewParts(rows: rows)
        p.rows.focus()
        p.send("PageDown")
        let row = "row 40"
        let place = try #require(p.frame(row))
        var next = rows
        next[3] = overviewRow(3, "row 13", .testQuestion(now: Self.now))
        next[5] = overviewRow(5, "row 15", .testFinished(now: Self.now))
        await p.apply(next)
        expectEqual(p.frame(row), place)
        // At the very top it shows.
        p.send("Home")
        await p.apply(rows)
        await p.apply(next)
        expectEqual(p.scrolled, 0)
        expectEqual(Array(p.shown.prefix(2)), ["# Needs attention", "row 13"])
    }

    // MARK: - Dismissing in the list

    // The × is over the row, which takes a click itself, so these are real clicks.
    @Test(arguments: sizes)
    func theButtonsOfARowDoWhatTheySay(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.six, size: size)
        p.selection.selectedId = Self.six[3].sessionId
        await p.settle()
        let window = SnapshotWindow(
            contentRect: p.body.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        p.body.removeFromSuperview()
        window.contentView = p.body
        let clicks = try RealClicks(window)
        defer { clicks.close() }
        // The button with a word is at the left, and the × or ✓ at the right.
        func press(_ name: String, word: Bool = false) async throws {
            p.body.layoutSubtreeIfNeeded()
            p.hover(name)
            let row = p.table.rect(ofRow: try #require(p.place(name)))
            let buttons = p.rows.buttons.frame
            let x = word ? buttons.minX + 20 : buttons.maxX - 12
            try clicks.click(
                .left, at: NSPoint(x: x, y: row.minY + buttons.midY), in: p.table)
            await p.settle()
        }
        // The × of a question, the tick of a response and the word in its heading.
        try await press("echo")
        expectEqual(p.source.rows[4].group, .dismissed)
        // Another row was selected, and still is.
        expectEqual(p.selected, "delta")
        try await press("charlie")
        expectEqual(p.source.rows[2].group, .idle)
        await p.apply(Self.six)
        try await press("New responses", word: true)
        expectEqual(p.source.rows[2].group, .idle)
        #expect(p.config.folded == OverviewConfig.standard.folded)
        // Answer selects the session and opens it.
        try await press("bravo", word: true)
        expectEqual(p.sinks.opened, [Self.six[1].sessionId])
        expectEqual(p.selected, "bravo")
        // Nothing was answered or stopped by any of it.
        #expect(p.sinks.holdOpened.isEmpty)
    }

    // They end where the words end, on the line of the words, so they're never over the project,
    // the context or the time.
    @Test(arguments: [370.0, 560, 685, 880])
    func theButtonsAreOnlyOverTheWords(_ width: Double) async throws {
        var rows = OverviewPictures.quiet
        rows[1].isDismissed = true
        let p = try await OverviewParts(rows: rows, size: NSSize(width: width, height: 900))
        p.model.pulls = PullsWaiting(toReview: ["a"], failedChecks: ["b"])
        p.model.unfoldAll(OverviewParts.panelID)
        await p.settle()
        var ends: Set<Double> = []
        for case .spot(let spot, let group) in p.rows.entries {
            let entry = OverviewRowsView.Entry.spot(spot, in: group)
            let line = try #require(p.rows.line(entry, now: p.now))
            let shape = p.rows.shape(group)
            p.hover(line.name)
            guard p.rows.buttons.superview != nil else {
                #expect([.working, .idle, .parked].contains(group), "\(line.name)")
                continue
            }
            let place = p.rows.buttons.frame
            expectEqual(place.maxX, width - shape.afterWords(line), "\(line.name)")
            // A button is 24 high, and the bar of the context ends at 24.
            #expect(!shape.hasTwoLines || place.midY - 12 > 24)
            if line.sign != .pulls, line.watch == nil { ends.insert(place.maxX) }
        }
        // One below the other, except in a narrow list, where only some have a second line.
        expectEqual(ends.count, width < 560 ? 2 : 1)
    }

    // The next D is about the next one in the group, and after the last one the keys start afresh.
    @Test func dGoesOnToTheNextOne() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.rows.focus()
        p.click("echo")
        p.send("d")
        await p.settle()
        expectEqual(p.selected, "bravo")
        p.send("d")
        await p.settle()
        expectEqual(p.source.rows.count { $0.group == .dismissed }, 2)
        #expect(p.model.selectedSpot == nil)
        expectEqual(p.shown.last, "> Dismissed")
        // A third one has nothing to act on.
        p.send("d")
        expectEqual(p.source.rows.count { $0.group == .dismissed }, 2)
        p.rows.undo(nil)
        await p.settle()
        expectEqual(p.source.rows.map(\.group)[1], .attention)
        // On a dismissed one it takes it back.
        p.model.toggleFold(OverviewParts.panelID, .dismissed)
        await p.settle()
        p.click("echo")
        p.send("d")
        await p.settle()
        expectEqual(p.shown, Self.sixShown)
    }

    // The menu of the Edit menu only offers what there is.
    @Test func undoIsOnlyThereWhenItDoesSomething() async throws {
        let p = try await OverviewParts(rows: Self.six)
        let item = NSMenuItem(
            title: "Undo", action: #selector(OverviewRowsView.undo(_:)), keyEquivalent: "z")
        #expect(!p.rows.validateMenuItem(item))
        p.model.mark(.dismiss, [Self.six[1].sessionId])
        #expect(p.rows.validateMenuItem(item))
    }

    // MARK: - The groups

    @Test func aHeadingFoldsItsGroupAndRemembersIt() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("Working")
        await p.settle()
        #expect(p.shown.contains("> Working") && !p.shown.contains("alpha"))
        await p.store.saveNow()
        let saved = await UIStateStore.open(
            file: p.folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        #expect(saved.state.overviewConfig(OverviewParts.panelID).folded.contains(.working))
        p.click("Working")
        await p.settle()
        expectEqual(p.shown, Self.sixShown)
    }

    // Left folds the group of the selected row, Down goes past it, and Right or Return opens it.
    @Test func theArrowsFoldAndOpenAGroup() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.rows.focus()
        p.click("foxtrot")
        p.send("ArrowLeft")
        await p.settle()
        expectEqual(p.selected, "> Working")
        p.send("ArrowDown")
        expectEqual(p.selected, "delta")
        p.send("ArrowUp")
        expectEqual(p.selected, "> Working")
        p.send("ArrowRight")
        await p.settle()
        expectEqual(p.selected, "alpha")
        p.send("ArrowLeft")
        p.send("Enter")
        await p.settle()
        expectEqual(p.selected, "alpha")
        expectEqual(p.shown, Self.sixShown)
        #expect(p.sinks.opened.isEmpty && p.sinks.holdOpened.isEmpty)
    }

    // The keys never act on a session that's hidden in a folded group.
    @Test func aKeyLeavesAHiddenSessionAlone() async throws {
        var rows = Self.six
        rows[1].isDismissed = true
        let p = try await OverviewParts(rows: rows)
        p.rows.focus()
        p.selection.selectedId = rows[1].sessionId
        await p.settle()
        for key in ["d", "o", "Enter"] { p.send(key) }
        #expect(p.source.rows[1].isDismissed)
        #expect(p.sinks.opened.isEmpty && p.sinks.holdOpened.isEmpty)
    }

    // MARK: - The clicks

    @Test func aClickSelectsAndADoubleClickOpens() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("delta")
        expectEqual(p.selected, "delta")
        #expect(p.window.firstResponder === p.rows)
        #expect(p.sinks.opened.isEmpty)
        p.doubleClick("alpha")
        expectEqual(p.sinks.opened, [Self.six[0].sessionId])
        // VoiceOver reads the selection of the table, which follows.
        await p.settle()
        expectEqual(p.table.selectedRowIndexes, p.place("alpha").map { IndexSet(integer: $0) })
        // A press and a release on two rows is no click.
        p.mouse(.leftMouseDown, "delta")
        p.mouse(.leftMouseUp, "charlie")
        expectEqual(p.selected, "alpha")
        // Nor is a second click on another row a double one.
        p.click("delta")
        p.mouse(.leftMouseDown, "charlie", clicks: 2)
        p.mouse(.leftMouseUp, "charlie", clicks: 2)
        expectEqual(p.sinks.opened.count, 1)
    }

    @Test func aDoubleClickOnASessionInATerminalGoesThere() async throws {
        var rows = Self.six
        rows[0].kind = .external
        let p = try await OverviewParts(rows: rows)
        var terminals: [String] = []
        p.model.openTerminal = { terminals.append($0) }
        p.doubleClick("alpha")
        expectEqual(terminals, [rows[0].sessionId])
        #expect(p.sinks.opened.isEmpty)
    }

    // O is the hold key of Open: while it's down, a click runs it on that row and keeps the
    // selection (D8).
    @Test func aDoubleClickDuringAHoldDoesNotOpen() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("delta")
        p.send("o")
        p.doubleClick("alpha")
        p.send("o", down: false)
        #expect(p.sinks.opened.isEmpty)
        #expect(p.sinks.holdOpened.contains(Self.six[0].sessionId))
        expectEqual(p.selected, "delta")
    }

    @Test func aRightClickShowsTheMenuAndKeepsTheSelection() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("delta")
        p.mouse(.rightMouseDown, "alpha")
        p.mouse(.leftMouseDown, "charlie", flags: .control)
        // The Show Menu action of VoiceOver gives it too.
        let place = try #require(p.place("bravo"))
        let view = try #require(p.table.rowView(atRow: place, makeIfNecessary: false))
        #expect(view.accessibilityPerformShowMenu())
        // A heading has none, and nor has the space under the rows.
        p.mouse(.rightMouseDown, "Working")
        p.table.send(
            .rightMouseDown, at: NSPoint(x: 40, y: p.table.bounds.maxY + 5), clicks: 1, flags: [])
        expectEqual(p.sinks.menus.map(\.id), ["alpha", "charlie", "bravo"])
        expectEqual(p.sinks.menus[0].point, p.rows.convert(p.point("alpha"), from: p.table))
        expectEqual(p.selected, "delta")
    }

    // MARK: - The keys

    @Test func theArrowsGoThroughTheRows() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.model.pulls = PullsWaiting(toReview: ["a", "b"])
        await p.settle()
        p.rows.focus()
        var seen: [String?] = []
        for _ in 0..<8 {
            p.send("ArrowDown")
            seen.append(p.selected)
        }
        expectEqual(
            seen,
            ["echo", "bravo", "Pull requests", "charlie", "alpha", "foxtrot", "delta", "delta"])
        p.send("ArrowUp")
        expectEqual(p.selected, "foxtrot")
        // Cmd with a number picks a session, and the pull requests aren't one.
        p.send("3", [.meta])
        expectEqual(p.selected, "charlie")
        // The answer was given elsewhere: the selection stays with the session.
        p.click("bravo")
        var rows = Self.six
        rows[1] = overviewRow(2, "bravo", .testWorking(now: Self.now))
        await p.apply(rows)
        expectEqual(p.selected, "bravo")
    }

    @Test func aNewSelectionScrollsItsRowIntoView() async throws {
        let p = try await OverviewParts(rows: Self.many(40))
        p.model.unfoldAll(OverviewParts.panelID)
        await p.settle()
        let last = try #require(p.shown.last)
        #expect(p.frame(last) == nil)
        p.rows.focus()
        p.send("ArrowUp")
        await p.settle()
        expectEqual(p.selected, last)
        #expect(p.frame(last).map(p.rows.bounds.contains) == true)
        // The heading that stays at the top never covers it.
        p.send("ArrowDown", [.meta])
        for _ in 0..<25 { p.send("ArrowUp") }
        await p.settle()
        let row = try #require(p.selected)
        #expect((p.frame(row)?.minY ?? 0) >= OverviewRowsView.headingUnits)
    }

    // The keys that no Bifrost key takes scroll the rows, and the others go on up.
    @Test func theScrollKeysScrollTheRows() async throws {
        let p = try await OverviewParts(rows: Self.many(40))
        #expect(!p.table.acceptsFirstResponder && !p.rows.canBecomeKeyView)
        p.rows.focus()
        p.send("PageDown")
        let page = p.scrolled
        #expect(page > 100)
        p.send("Space")
        expectEqual(p.scrolled, 2 * page)
        p.send("Space", [.shift])
        p.send("PageUp")
        expectEqual(p.scrolled, 0)
        p.send("End")
        expectEqual(p.scrolled, p.table.frame.height - p.rows.bounds.height)
        p.send("Home")
        expectEqual(p.scrolled, 0)
        p.send("q")
        p.send("End", [.meta])
        expectEqual(p.scrolled, 0)
        expectEqual(p.content.keys.first, "q")
        expectEqual(p.content.keys.count, 2)
        let focus = KeyFocus(p.window.firstResponder, in: p.window)
        expectEqual(focus.target?.overviewRows, "overview:1")
    }

    // MARK: - The ages

    @Test func theAgeChangesAtItsMinute() async throws {
        var activity = SessionActivity.testFinished(now: Self.now)
        activity.since = Self.now - 59_000
        let p = try await OverviewParts(rows: [overviewRow(1, "alpha", activity)])
        expectEqual(p.line("alpha")?.age, "now")
        await p.clock.waitForSleepers(exactly: 1)
        let drawn = p.rows.drawn
        p.wall.advance(1)
        p.clock.advance(by: .seconds(1))
        await waitUntil { p.rows.drawn > drawn }
        expectEqual(p.line("alpha")?.age, "1 min")
        await p.clock.waitForSleepers(exactly: 1)
    }

    // Out of the window, in a minimised frame or behind other windows the timer rests, and the
    // ages are right again as soon as somebody can see them.
    @Test func theTimerRestsWhileNobodySeesTheRows() async throws {
        let rows = [overviewRow(1, "alpha", .testFinished(now: Self.now))]
        let p = try await OverviewParts(rows: rows)
        await p.clock.waitForSleepers(exactly: 1)
        p.body.removeFromSuperview()
        await p.clock.waitUntilNoSleepers()
        var drawn = p.rows.drawn
        p.content.addSubview(p.body)
        #expect(p.rows.drawn > drawn)
        await p.clock.waitForSleepers(exactly: 1)
        p.content.isHidden = true
        await p.clock.waitUntilNoSleepers()
        drawn = p.rows.drawn
        p.content.isHidden = false
        #expect(p.rows.drawn > drawn)
        await p.clock.waitForSleepers(exactly: 1)
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: p.window)
        await p.clock.waitUntilNoSleepers()
    }
}

extension OverviewModel {
    // Every group with its rows, for a test that looks at all of them.
    func unfoldAll(_ panel: PanelID) { edit(panel) { $0.folded = [] } }
}
