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

// The tiles of an Overview as somebody uses them: what shows, what stays where it is while the
// pointer is over them, the clicks and the keys (docs/behaviour/overview.md). Where everything goes
// is in TileLayoutTests.
@Suite("Overview tiles view", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct TilesViewTests {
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

    private static func working(_ count: Int) -> [SessionRow] {
        (0..<count).map { overviewRow($0, "row \($0 + 10)", .testWorking(now: now)) }
    }

    // MARK: - What shows

    @Test(arguments: sizes)
    func eachSessionIsInItsTile(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.six, size: size)
        expectEqual(p.shown, Self.sixShown)
        #expect(p.list.empty.isHidden)
        await p.apply([])
        #expect(!p.list.empty.isHidden && p.shown.isEmpty)
    }

    // A list that hasn't loaded, as while a slow login shell answers, doesn't say there's nothing.
    @Test func aListThatStillLoadsIsNotEmpty() async throws {
        let p = try await OverviewParts(rows: [])
        p.sessions.read(from: FakeRowSource())
        await p.settle()
        expectEqual(p.list.input?.listStarts, true)
    }

    // The error line has the reason of a failed update, or of a missing claude. A good update hides
    // it, and the tiles stay all the while.
    @Test func theErrorLineShowsTheReasonOfTheSessionList() async throws {
        let p = try await OverviewParts(rows: Self.six)
        #expect(p.body.errorLine.isHidden)
        p.source.apply(rows: Self.six, error: .commandFailed(detail: "exit 1"))
        await waitUntil { !p.body.errorLine.isHidden }
        expectEqual(
            p.body.errorLine.label.stringValue,
            OverviewProblem.failed(updatedAt: p.sessions.updatedAt))
        expectEqual(p.shown, Self.sixShown)
        p.body.layoutSubtreeIfNeeded()
        expectEqual(p.body.errorLine.frame.maxY, p.body.bounds.maxY)
        expectEqual(p.body.list.frame.maxY, p.body.errorLine.frame.minY)
        p.source.apply(rows: Self.six, error: nil)
        await waitUntil { p.body.errorLine.isHidden }
        p.sessions.claudeMissing()
        await waitUntil { !p.body.errorLine.isHidden }
        expectEqual(p.body.errorLine.label.stringValue, AgentListError.claudeNotFound.message)
    }

    // It all depends on the contents and the size, so nothing else lays it out again: not the
    // pointer, a selection, the minutes or what a tool does.
    @Test func onlyWhatChangesTheTilesLaysThemOutAgain() async throws {
        let p = try await OverviewParts(rows: Self.six)
        let layouts = p.list.tilesScene.layouts
        p.hover("alpha")
        p.hover(nil)
        p.model.select(.row(Self.six[0].sessionId))
        await p.settle()
        p.wall.advance(600)
        var rows = Self.six
        rows[0].activity.tool = ToolRun("npm run build", since: Self.now)
        await p.apply(rows)
        expectEqual(p.line("alpha")?.text, "npm run build")
        expectEqual(p.list.tilesScene.layouts, layouts)
        rows[0].name = "alpha with a longer name"
        await p.apply(rows)
        expectEqual(p.list.tilesScene.layouts, layouts + 1)
    }

    // MARK: - Nothing moves under the pointer

    @Test(arguments: sizes)
    func nothingMovesWhileThePointerIsOverTheTiles(_ size: NSSize) async throws {
        let p = try await OverviewParts(rows: Self.six, size: size)
        p.hover("foxtrot")
        let places = p.list.tilesScene.layout
        // One is answered, one is done, one goes and one comes.
        var rows = Self.six
        rows[1] = overviewRow(2, "bravo", .testWorking(now: Self.now))
        rows[5] = overviewRow(6, "foxtrot", .testFinished(now: Self.now))
        rows.remove(at: 3)
        rows.append(overviewRow(7, name: "golf"))
        await p.apply(rows)
        expectEqual(p.shown, Self.sixShown)
        expectEqual(p.list.tilesScene.layout, places)
        // They say what they do now, and the headings count.
        #expect(p.line("bravo")?.state == nil)
        let heading = p.list.tilesScene.tiles.first { $0.id.kind == .attention }
        expectEqual(heading?.count, 1)
        p.hover(nil)
        await p.settle()
        expectEqual(
            p.shown,
            [
                "# Needs attention", "echo", "# New responses", "charlie", "foxtrot", "# Working",
                "alpha", "bravo", "# Idle", "golf",
            ])
    }

    // There's no notification while Bifrost is in front, so somebody could miss what can't go on
    // without them. That comes in at once under what was there, and the rest still waits.
    @Test(arguments: [true, false])
    func whatNeedsAttentionComesInAtOnce(hasCard: Bool) async throws {
        let p = try await OverviewParts(rows: Self.six)
        if hasCard { p.click("foxtrot") } else { p.hover("foxtrot") }
        await p.endClick()
        await p.settle()
        var rows = Self.six
        rows[0] = overviewRow(1, "alpha", .testTwoQuestions(now: Self.now))
        rows[2] = overviewRow(3, "charlie", .testWorking(now: Self.now))
        rows.append(overviewRow(7, "golf", .testError(now: Self.now)))
        rows.append(overviewRow(8, "hotel", .testApproval(now: Self.now)))
        rows.append(overviewRow(9, name: "india"))
        await p.apply(rows)
        expectEqual(
            p.shown,
            [
                "# Needs attention", "echo", "bravo", "golf", "hotel", "alpha", "# New responses",
                "charlie", "# Working", "foxtrot", "# Idle", "delta",
            ])
        let counts = p.list.tilesScene.tiles.map { "\($0.id.kind) \($0.count)" }
        expectEqual(counts, ["attention 5", "newResponse 0", "working 2", "idle 2"])
        expectEqual(p.model.card != nil, hasCard)
        p.model.closeCard()
        p.hover(nil)
        await p.settle()
        expectEqual(
            p.shown,
            [
                "# Needs attention", "golf", "echo", "hotel", "bravo", "alpha", "# Working",
                "charlie", "foxtrot", "# Idle", "delta", "india",
            ])
    }

    // It waits until a click is over, also for as long as that can become a double-click, or the
    // click would end on another row than it began.
    @Test func nothingComesInDuringAClick() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.hover("delta")
        p.mouse(.leftMouseDown, "delta")
        let asks = overviewRow(7, "golf", .testQuestion(now: Self.now))
        await p.apply(Self.six + [asks])
        expectEqual(p.shown, Self.sixShown)
        p.mouse(.leftMouseUp, "delta")
        expectEqual(p.selected, "delta")
        await p.settle()
        expectEqual(p.shown, Self.sixShown)
        await p.endClick()
        #expect(p.shown.contains("golf"))
    }

    // It's the same while a card is open, as that's about one of the rows. A dismissal in it lets
    // them go to their places.
    @Test func nothingMovesUnderAnOpenCard() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("echo")
        await p.settle()
        await p.apply(Self.six + [overviewRow(7, name: "golf")])
        expectEqual(p.shown, Self.sixShown)
        p.send("d")
        await p.settle()
        #expect(p.shown.contains("golf"))
        expectEqual(p.selected, "bravo")
        expectEqual(p.model.card?.spot, .row(Self.six[1].sessionId))
    }

    // Somebody who uses a key knows where they are, so the tiles are up to date for it.
    @Test func aKeyShowsWhatIsNew() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.list.focus()
        p.hover("delta")
        await p.apply(Array(Self.six.dropLast()))
        #expect(p.shown.contains("foxtrot"))
        p.send("ArrowRight")
        await p.settle()
        #expect(!p.shown.contains("foxtrot"))
        // And it stays from there on, once the pointer moves again.
        p.hover("delta")
        await p.apply(Self.six)
        #expect(!p.shown.contains("foxtrot"))
        // A pointer that's left behind in the tiles doesn't keep them as they are, whether somebody
        // goes to another app or to another window of this one.
        p.window.resignKey()
        expectEqual(p.shown, Self.sixShown)
    }

    // Not only Bifrost's own keys: somebody who types anywhere isn't about to click a row. The
    // pointer that still rests there holds nothing until it moves.
    @Test func typingInAFieldShowsWhatIsNew() async throws {
        let p = try await OverviewParts(rows: Self.six)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 60, height: 20))
        p.content.addSubview(field)
        #expect(p.window.makeFirstResponder(field))
        let fewer = Array(Self.six.dropLast())
        p.hover("delta")
        await p.apply(fewer)
        #expect(p.shown.contains("foxtrot"))
        p.send("a")
        expectEqual(field.string, "a")
        #expect(!p.shown.contains("foxtrot"))
        await p.apply(Self.six)
        expectEqual(p.shown, Self.sixShown)
        p.hover("delta")
        await p.apply(fewer)
        #expect(p.shown.contains("foxtrot"))
    }

    // It's the first half of a click on the row under the pointer, so that has to stay there.
    @Test func aHoldKeyLeavesTheRowsForItsClick() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.list.focus()
        p.hover("delta")
        await p.apply(Array(Self.six.dropLast()))
        p.send("o")
        #expect(p.shown.contains("foxtrot"))
        p.click("delta")
        expectEqual(p.sinks.holdOpened, [Self.six[3].sessionId])
    }

    // Under a panel, a card or a menu nobody can click a row, and with another app or window in
    // front the first click does nothing to one.
    @Test func thePointerOnlyHoldsTilesThatItCouldClick() async throws {
        let p = try await OverviewParts(rows: Self.six)
        let fewer = Array(Self.six.dropLast())
        let over = NSView(frame: p.content.bounds)
        p.content.addSubview(over)
        p.hover("delta")
        await p.apply(fewer)
        #expect(!p.shown.contains("foxtrot"))
        over.removeFromSuperview()
        p.hover("delta")
        await p.apply(Self.six)
        #expect(!p.shown.contains("foxtrot"))
        // One that opens over a pointer that rests.
        p.content.addSubview(over)
        await p.apply(Self.six + [overviewRow(7, name: "golf")])
        #expect(p.shown.contains("golf"))
        over.removeFromSuperview()
        let menu = MenuDriver()
        menu.show([.item(MenuItemSpec(id: "alpha", label: "Alpha"))], in: p.window)
        p.hover("delta")
        await p.apply(fewer)
        #expect(!p.shown.contains("foxtrot"))
        menu.menu.close()
        p.window.actsAsKey = false
        p.hover("delta")
        await p.apply(Self.six)
        expectEqual(p.shown, Self.sixShown)
    }

    // A response that came in while the pointer held the tiles stays new, as nobody has seen it.
    @Test func markAllAsReadTakesOnlyWhatShows() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("New responses")
        p.hover("charlie")
        await p.apply(Self.six + [overviewRow(7, "golf", .testFinished(now: Self.now))])
        #expect(!p.shown.contains("golf"))
        p.list.pick(.all(.newResponse))
        await p.settle()
        expectEqual(p.source.rows.filter { $0.group == .newResponse }.map(\.name), ["golf"])
    }

    // MARK: - Dismissing in the tiles

    // The next D is about the next one in the tile, and after the last one the keys start afresh.
    @Test func dGoesOnToTheNextOne() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("echo")
        p.send("d")
        await p.settle()
        expectEqual(p.selected, "bravo")
        p.send("d")
        await p.settle()
        expectEqual(p.source.rows.count { $0.group == .dismissed }, 2)
        #expect(p.model.selectedSpot == nil)
        await waitUntil { !p.body.note.isHidden }
        // A third one has nothing to act on.
        p.send("d")
        expectEqual(p.source.rows.count { $0.group == .dismissed }, 2)
        p.list.undo(nil)
        await p.settle()
        expectEqual(p.source.rows.map(\.group)[1], .attention)
        // On a dismissed one it takes it back.
        p.click("echo")
        p.send("d")
        await p.settle()
        expectEqual(p.shown, Self.sixShown)
    }

    // The menu of the Edit menu only offers what there is.
    @Test func undoIsOnlyThereWhenItDoesSomething() async throws {
        let p = try await OverviewParts(rows: Self.six)
        let item = NSMenuItem(
            title: "Undo", action: #selector(OverviewListView.undo(_:)), keyEquivalent: "z")
        #expect(!p.list.validateMenuItem(item))
        p.model.mark(.dismiss, [Self.six[1].sessionId])
        #expect(p.list.validateMenuItem(item))
    }

    // MARK: - The large tile

    @Test func aHeadingMakesItsTileLargeAndSmallAgain() async throws {
        let p = try await OverviewParts(rows: Self.working(40) + Self.six)
        #expect(p.shown.contains { $0.hasSuffix(" more") })
        p.click("Working")
        expectEqual(p.list.large, .working)
        // Everything in it is there, and the others are a heading each.
        expectEqual(p.list.tilesScene.layout.rows.count, 42)
        #expect(p.shown.contains("# Needs attention") && !p.shown.contains("echo"))
        p.click("Idle")
        expectEqual(p.list.large, .idle)
        p.send("Escape")
        #expect(p.list.large == nil)
        #expect(p.content.keys.isEmpty)
        // The next one isn't for the tiles any more, so it goes on and opens Settings.
        p.send("Escape")
        expectEqual(p.content.keys, ["\u{1B}"])
    }

    // "80 more" does the same, and so does a key that gets to one of those.
    @Test func whatHasNoRoomShowsInALargeTile() async throws {
        let p = try await OverviewParts(rows: Self.working(120))
        let more = try #require(p.shown.first { $0.hasSuffix(" more") })
        p.click(more)
        expectEqual(p.list.large, .working)
        p.send("Escape")
        p.send("ArrowUp")
        await p.settle()
        expectEqual(p.selected, "row 129")
        expectEqual(p.list.large, .working)
        #expect(p.frame("row 129") != nil)
        // Its last session went, so there's nothing left to be large.
        await p.apply(Self.six.filter { $0.name == "delta" })
        #expect(p.list.large == nil)
    }

    @Test func theButtonOfALargeTileIsForAllOfIt() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.model.pulls = PullsWaiting(toReview: ["a"], failedChecks: ["b"])
        await p.settle()
        func press() throws {
            let rect = try #require(p.list.tilesScene.button).rect
            let point = NSPoint(x: rect.x + 20, y: rect.y + rect.h / 2)
            p.list.mouse(.leftMouseDown, at: point)
            p.list.mouse(.leftMouseUp, at: point)
        }
        p.click("New responses")
        try press()
        await p.settle()
        #expect(p.source.rows.allSatisfy { $0.group != .newResponse })
        p.click("Pull requests")
        try press()
        #expect(p.model.arePullsDismissed)
        p.click("Working")
        #expect(p.list.tilesScene.button == nil)
    }

    // Whoever reads further down keeps their place when a session comes or goes.
    @Test func whatArrivesDoesNotScrollALargeTile() async throws {
        let rows = Self.working(40)
        let p = try await OverviewParts(rows: rows)
        p.click("Working")
        p.send("PageDown")
        let place = p.list.tilesScene.offset
        #expect(place > 100)
        await p.apply(rows + [Self.six[1]])
        expectEqual(p.list.tilesScene.offset, place)
        p.send("End")
        let layout = try #require(p.list.tilesScene.layout.scroll)
        expectEqual(p.list.tilesScene.offset, layout.contentHeight - layout.rect.h)
        p.send("Home")
        expectEqual(p.list.tilesScene.offset, 0)
        // The keys that nobody took go on up.
        p.send("q")
        p.send("End", [.meta])
        expectEqual(p.content.keys.count, 2)
        #expect(!p.list.canBecomeKeyView)
    }

    // MARK: - The clicks

    // Both are there at once, and a double-click opens the session, which closes the card again.
    @Test func aClickShowsTheCardAndADoubleClickOpens() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.click("delta")
        expectEqual(p.selected, "delta")
        let card = OverviewCard(
            subject: .spot(.row(Self.six[3].sessionId)), panel: p.list.panel)
        expectEqual(p.model.card, card)
        #expect(p.window.firstResponder === p.list)
        #expect(p.sinks.opened.isEmpty)
        // On the same one it closes the card and keeps the selection.
        p.click("delta")
        #expect(p.model.card == nil)
        expectEqual(p.selected, "delta")
        p.doubleClick("alpha")
        expectEqual(p.sinks.opened, [Self.six[0].sessionId])
        #expect(p.model.card == nil)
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
        // A heading has none.
        p.mouse(.rightMouseDown, "Working")
        expectEqual(p.sinks.menus.map(\.id), ["alpha", "charlie"])
        let alpha = try #require(p.frame("alpha"))
        expectEqual(p.sinks.menus[0].point, NSPoint(x: alpha.midX, y: alpha.midY))
        expectEqual(p.selected, "delta")
    }

    // MARK: - The keys

    // Up and Down go through all of them, tile by tile, and Left and Right to the tile beside it.
    @Test func theArrowsGoThroughTheTiles() async throws {
        let p = try await OverviewParts(rows: Self.six, size: OverviewParts.wide)
        p.model.pulls = PullsWaiting(toReview: ["a", "b"])
        await p.settle()
        p.list.focus()
        var seen: [String?] = []
        for _ in 0..<8 {
            p.send("ArrowDown")
            seen.append(p.selected)
        }
        expectEqual(
            seen,
            ["echo", "bravo", "charlie", "alpha", "foxtrot", "Awaiting review", "delta", "delta"])
        p.send("ArrowLeft")
        expectEqual(p.selected, "Awaiting review")
        p.send("ArrowRight")
        expectEqual(p.selected, "delta")
        // Cmd with a number picks a session, and the pull requests aren't one.
        p.send("6", [.meta])
        expectEqual(p.selected, "delta")
        // The answer was given elsewhere: the selection stays with the session.
        p.click("bravo")
        var rows = Self.six
        rows[1] = overviewRow(2, "bravo", .testWorking(now: Self.now))
        await p.apply(rows)
        expectEqual(p.selected, "bravo")
    }

    // Space shows the card of what's selected, and Space or Esc closes it.
    @Test func spaceShowsTheCard() async throws {
        let p = try await OverviewParts(rows: Self.six)
        p.list.focus()
        p.send("Space")
        #expect(p.model.card == nil)
        p.send("ArrowDown")
        p.send("Space")
        expectEqual(p.model.card?.spot, .row(Self.six[4].sessionId))
        // The arrows take it along.
        p.send("ArrowDown")
        expectEqual(p.model.card?.spot, .row(Self.six[1].sessionId))
        p.send("Space")
        #expect(p.model.card == nil)
        p.send("Space")
        p.send("Escape")
        #expect(p.model.card == nil && p.content.keys.isEmpty)
    }

    // MARK: - The ages

    @Test func theAgeChangesAtItsMinute() async throws {
        var activity = SessionActivity.testFinished(now: Self.now)
        activity.since = Self.now - 59_000
        let p = try await OverviewParts(rows: [overviewRow(1, "alpha", activity)])
        expectEqual(p.line("alpha")?.age, "now")
        await p.clock.waitForSleepers(exactly: 1)
        p.wall.advance(1)
        p.clock.advance(by: .seconds(1))
        await waitUntil { p.line("alpha")?.age == "1 min" }
        await p.clock.waitForSleepers(exactly: 1)
    }

    // Out of the window, in a minimised frame or behind other windows the timer rests, and the
    // ages are right again as soon as somebody can see them.
    @Test func theTimerRestsWhileNobodySeesTheTiles() async throws {
        let rows = [overviewRow(1, "alpha", .testFinished(now: Self.now))]
        let p = try await OverviewParts(rows: rows)
        await p.clock.waitForSleepers(exactly: 1)
        p.body.removeFromSuperview()
        await p.clock.waitUntilNoSleepers()
        p.wall.advance(60)
        p.content.addSubview(p.body)
        expectEqual(p.line("alpha")?.age, "7 min")
        await p.clock.waitForSleepers(exactly: 1)
        p.content.isHidden = true
        await p.clock.waitUntilNoSleepers()
        p.wall.advance(60)
        p.content.isHidden = false
        expectEqual(p.line("alpha")?.age, "8 min")
        await p.clock.waitForSleepers(exactly: 1)
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: p.window)
        await p.clock.waitUntilNoSleepers()
    }
}
