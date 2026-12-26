import AppKit
import BifrostKeyboard
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviewsUI

// The caret, the pointer and copying in the view itself, with the keys as a keyboard sends them.
@Suite("typing and pointing in the code", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct CodeViewTextTests {
    private final class Heard { var events: [DiffEvent] = [] }

    // The window in front, which a window of a test never really is.
    private final class KeyWindow: NSWindow {
        var isInFront = true
        override var isKeyWindow: Bool { isInFront }
    }

    private let view = CodeView()
    private let heard = Heard()
    private let window: KeyWindow
    private let id = UUID()

    init() {
        UITestApp.prepare()
        window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.code.pasteboard = NSPasteboard(name: .init("bifrost-code-\(UUID().uuidString)"))
        window.makeFirstResponder(view.code)
        window.layoutIfNeeded()
    }

    // MARK: - Making and doing things

    private func files(_ lines: [Int?]) throws -> [FileShown] {
        try lines.enumerated().map { index, count in
            FileShown(path: "\(index)", diff: try count.map { try Workspace.diff($0) })
        }
    }

    // Forty lines, of which the old 20 became the new 20 and 21.
    private func edited() throws -> FileShown {
        var new = (1...40).map { "line \($0)" }
        new.replaceSubrange(19...19, with: ["twenty", "and a half"])
        let diff = try #require(
            FileDiff(
                old: (1...40).map { "line \($0)" }, new: new,
                changes: [LineChange(old: 20..<21, new: 20..<22)]))
        return FileShown(path: "0", opened: [1..<50], diff: diff)
    }

    private func show(
        _ files: [FileShown], comparison: UUID? = nil, layout: DiffLayout = .unified,
        matches: [LineMatch] = [], match: LineMatch? = nil, actions: CodeActions = CodeActions(),
        jump: DiffJump? = nil
    ) {
        view.show(
            DiffShown(
                layout: layout, comparison: comparison ?? id, files: files, matches: matches,
                match: match, header: { AnyView(Text($0)) }, card: { AnyView(Text($0)) },
                actions: actions),
            jump: jump, size: 12
        ) { [heard] in heard.events.append($0) }
        window.layoutIfNeeded()
    }

    private func press(_ key: String, _ mods: Set<USKeyboard.Mod> = [], times: Int = 1) throws {
        for _ in 0..<times {
            let event = try #require(
                USKeyboard.keyEvent(
                    down: true, id: key, mods: mods, isRepeat: false, window: window))
            window.firstResponder?.keyDown(with: event)
        }
        window.layoutIfNeeded()
    }

    private func place(_ line: Int, _ at: Int = 0, _ path: String = "0") -> CodePlace {
        CodePlace(path: path, side: .right, line: line, at: at)
    }

    private var caret: CodePlace? { view.selection.caret }
    private var look: CodeLook { view.rows.geometry.look }

    private func scroll(to y: Double) {
        view.contentView.scroll(to: NSPoint(x: 0, y: y))
        view.reflectScrolledClipView(view.contentView)
        window.layoutIfNeeded()
    }

    // The point of a place in the code, a little to the right so it's on the letter.
    private func point(_ place: CodePlace) throws -> NSPoint {
        let rect = try #require(view.codeLines.rect(place))
        return NSPoint(x: rect.minX + 1, y: rect.midY)
    }

    private func mouse(
        _ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1,
        _ flags: NSEvent.ModifierFlags = []
    ) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: view.code.convert(point, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 1))
        switch type {
        case .leftMouseDown: view.code.mouseDown(with: event)
        case .leftMouseDragged: view.code.mouseDragged(with: event)
        case .leftMouseUp: view.code.mouseUp(with: event)
        default: view.code.mouseMoved(with: event)
        }
    }

    private func click(
        _ place: CodePlace, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []
    ) throws {
        try mouse(.leftMouseDown, try point(place), clicks: clicks, flags)
        try mouse(.leftMouseUp, try point(place), clicks: clicks, flags)
    }

    private func copied() -> String? {
        view.code.pasteboard.clearContents()
        view.code.copy(nil)
        return view.code.pasteboard.string(forType: .string)
    }

    private var moved: [(LinePlace, [FindingPlace])] {
        heard.events.compactMap { event -> (LinePlace, [FindingPlace])? in
            if case .moved(let caret, let selection) = event { (caret, selection) } else { nil }
        }
    }

    // MARK: - The caret

    // It's there without a click, and you can see it.
    @Test func theFirstArrowWorksWithoutAClick() async throws {
        show(try files([100, 100]))
        #expect(caret == place(1) && !view.caretView.isHidden)
        #expect(view.caretView.frame.height > 10 && view.caretView.frame.width == look.caret)
        try press("ArrowDown", times: 2)
        try press("ArrowRight", [.shift], times: 3)
        #expect(caret == place(3, 3) && view.caretView.isHidden)
        await waitUntil { moved.last?.1.isEmpty == false }
        expectEqual(moved.last?.0, place(3).linePlace)
        expectEqual(moved.last?.1, [FindingPlace(path: "0", line: 3, side: .right)])
    }

    // Holding Down through a file and into the next one. The caret is always in clear sight with
    // rows to read ahead of it, and so it is on the way back up, where the header is in the way.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func aHeldArrowKeepsTheCaretInSight(_ layout: DiffLayout) throws {
        show(try files([80, 80]), layout: layout)
        for (key, way) in [("ArrowDown", 1), ("ArrowUp", -1)] {
            for _ in 0..<159 {
                try press(key)
                #expect(view.isCaretInSight)
                let rect = try #require(caret.flatMap { view.codeLines.rect($0) })
                let isNearAnEnd = view.top == 0 || view.bottom >= view.rows.height - look.end
                let ahead =
                    way > 0
                    ? view.bottom - Double(rect.maxY) : Double(rect.minY) - view.clear.lowerBound
                #expect(isNearAnEnd || ahead >= look.ahead * look.row - 0.01)
            }
            expectEqual(caret, (way > 0 ? place(80, 0, "1") : place(1)))
        }
    }

    // Looking somewhere else leaves the caret alone, and the next arrow goes back to it.
    @Test func scrollingLeavesTheCaretAlone() async throws {
        show(try files([300]))
        try press("ArrowDown", times: 4)
        scroll(to: 3000)
        #expect(caret == place(5) && view.top == 3000 && !view.isCaretInSight)
        try press("PageDown")
        #expect(view.top > 3300 && caret == place(5))
        // A key for a comment has to know that nobody can see that line.
        await waitUntil {
            if case .inSight(let sight) = heard.events.last { !sight.caret } else { false }
        }
        try press("ArrowDown")
        #expect(caret == place(6) && view.isCaretInSight)
    }

    @Test func aFileYouGoToHasTheCaret() throws {
        var shown = try files([100, nil, 100])
        shown[2].folded = true
        show(shown, jump: DiffJump(to: .file("1"), takesFocus: true))
        // Until its lines are there, an arrow can't move something nobody sees.
        try press("ArrowDown")
        shown[1].diff = try Workspace.diff(50)
        show(shown)
        #expect(caret == place(1, 0, "1") && view.isCaretInSight)
        // Scrolling away before they come means you didn't want to be there.
        shown[1].diff = nil
        shown[0].diff = try Workspace.diff(101)
        show(shown, comparison: UUID(), jump: DiffJump(to: .file("1"), takesFocus: true))
        scroll(to: 200)
        shown[1].diff = try Workspace.diff(50)
        show(shown, comparison: view.shown?.comparison)
        expectEqual(caret?.path, "0")
        // A folded one has no line, and the next key goes on from its header.
        show(
            shown, comparison: view.shown?.comparison,
            jump: DiffJump(to: .file("2"), takesFocus: true))
        try press("ArrowUp")
        #expect(caret?.path == "1" && caret?.line == 50)
    }

    // A file that isn't loaded stops the caret until it is, as its lines would be skipped.
    @Test func theCaretWaitsForAFileThatsLoading() async throws {
        var shown = try files([10, nil])
        show(shown)
        try press("ArrowDown", times: 12)
        expectEqual(caret, place(10, 0))
        await waitUntil { heard.events.contains(.needs(path: "1")) }
        shown[1].diff = try Workspace.diff(50)
        show(shown)
        expectEqual(caret, place(1, 0, "1"))
        try press("ArrowDown", [.meta])
        #expect(caret?.line == 50 && view.bottom >= view.rows.height - 1)
    }

    // The same number may be another line after a push, so nothing stays marked on it.
    @Test func afterAPushTheCaretIsntOnAnotherLine() throws {
        show(try files([100]))
        try press("ArrowDown", times: 5)
        try press("ArrowRight", [.shift])
        show(try files([100]), comparison: UUID())
        #expect(caret == place(6, 1) && view.selection.isEmpty)
        let new = try #require(
            FileDiff(
                old: [], new: (1...100).map { "other \($0)" },
                changes: [LineChange(old: 1..<1, new: 1..<101)]))
        show([FileShown(path: "0", diff: new)], comparison: UUID())
        expectEqual(caret, place(1))
    }

    // The files load again after a push. Once they're there you're at the same line, at the same
    // height, with the caret on it, and a longer file above it makes no difference.
    @Test func aPushLeavesYouWhereYouWere() throws {
        show(try files([60, 100]))
        try press("ArrowDown", times: 100)
        try press("ArrowRight", times: 4)
        let caret = try #require(caret)
        #expect(caret.path == "1" && caret.at == 4)
        func height() throws -> Double {
            Double(try #require(view.codeLines.rect(caret)).minY) - view.top
        }
        let before = try height()
        let push = UUID()
        show(try files([nil, nil]), comparison: push)
        show(try files([nil, 100]), comparison: push)
        #expect(try height() == before && self.caret == caret && view.isCaretInSight)
        show(try files([80, 100]), comparison: push)
        #expect(try height() == before && self.caret == caret)
        // Without the caret in sight it's the first line you can see.
        scroll(to: view.top + 700)
        let (top, first) = (view.top, try #require(view.rows.spot(at: view.clear.lowerBound)))
        let next = UUID()
        show(try files([nil, nil]), comparison: next)
        show(try files([80, nil]), comparison: next)
        show(try files([80, 100]), comparison: next)
        #expect(view.top == top && view.rows.spot(at: view.clear.lowerBound) == first)
        #expect(self.caret != caret && view.isCaretInSight)
    }

    // The old side of the file you're in is another one after "Changed since viewed".
    @Test func aShorterLineUnderTheCaretTakesKeys() throws {
        var file = try edited()
        show([file], layout: .sideBySide)
        try press("ArrowLeft", [.meta, .alt])
        try press("ArrowDown", times: 2)
        try press("ArrowRight", [.shift], times: 5)
        file.diff = FileDiff(
            old: (1...40).map { "\($0)" }, new: (1...40).map { "line \($0)" },
            changes: [LineChange(old: 1..<41, new: 1..<41)])
        show([file], layout: .sideBySide)
        expectEqual(copied(), "3")
        try press("ArrowLeft", [.shift])
        expectEqual(caret, CodePlace(path: "0", side: .left, line: 3))
    }

    // Side by side, the pane you're in is the one with the caret and its line.
    @Test func theOtherPaneIsAKeyAway() throws {
        show([try edited()], layout: .sideBySide)
        try press("ArrowDown", times: 4)
        func current() -> [DiffSide] {
            view.code.subviews.compactMap { $0 as? CodeCell }.filter { !$0.isHidden }
                .flatMap { $0.shows?.sides ?? [] }.filter(\.isCurrent).map(\.side)
        }
        #expect(caret?.side == .right && current() == [.right])
        try press("ArrowLeft", [.meta, .alt])
        #expect(caret == CodePlace(path: "0", side: .left, line: 5) && current() == [.left])
        try press("ArrowDown", times: 15)
        // The old text has no line beside the second new one.
        expectEqual(caret, CodePlace(path: "0", side: .left, line: 20))
        try press("ArrowDown")
        expectEqual(caret, CodePlace(path: "0", side: .left, line: 21))
        try press("ArrowRight", [.meta, .alt])
        expectEqual(caret, place(22))
    }

    // MARK: - Focus

    @Test func aSelectionStaysWhileSomethingElseHasTheKeys() throws {
        show(try files([100]))
        try press("ArrowDown", [.shift])
        func isActive() -> [Bool] {
            view.code.subviews.compactMap { $0 as? CodeCell }.filter { !$0.isHidden }
                .compactMap(\.shows).filter { $0.sides[0].selected != nil }.map(\.isActive)
        }
        #expect(isActive() == [true, true] || isActive() == [true])
        window.isInFront = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(!isActive().isEmpty && !isActive().contains(true))
        window.isInFront = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(!isActive().contains(false))
        window.makeFirstResponder(nil)
        #expect(!isActive().isEmpty && !isActive().contains(true))
        expectEqual(view.selection.text(view.codeLines), "let line1 = 1\n")
    }

    // MARK: - The pointer

    @Test func aClickPutsTheCaretWhereItIs() throws {
        show(try files([100]))
        try click(place(4, 6))
        #expect(caret == place(4, 6) && view.selection.isEmpty)
        try click(place(6, 2), .shift)
        expectEqual(copied(), "ne4 = 4\nlet line5 = 5\nle")
        try click(place(4, 6), clicks: 2)
        expectEqual(copied(), "line4")
        try click(place(4, 6), clicks: 3)
        expectEqual(copied(), "let line4 = 4")
        // Beside the end of a line it's the end of it.
        try mouse(.leftMouseDown, NSPoint(x: 800, y: try point(place(5)).y))
        try mouse(.leftMouseUp, NSPoint(x: 800, y: try point(place(5)).y))
        expectEqual(caret, place(5, 13))
    }

    // Held below the edge it goes on scrolling, as it does in any text.
    @Test func aDragGoesOnPastTheEdge() async throws {
        show(try files([300]), actions: CodeActions([action("Comment")]))
        try mouse(.leftMouseDown, try point(place(3, 4)))
        try mouse(.leftMouseDragged, NSPoint(x: 200, y: view.bottom + 60))
        for _ in 0..<30 { view.dragOn() }
        #expect(view.top > 500 && view.selectionMenu.isHidden)
        let line = try #require(caret?.line)
        #expect(line > 40)
        try mouse(.leftMouseUp, NSPoint(x: 200, y: view.bottom - 60))
        #expect(view.drag == nil && copied()?.hasPrefix("line3 = 3\nlet line4 = 4\n") == true)
        await waitUntil { moved.last?.1.first?.startLine == 3 }
        await waitUntil { isMenuOpen }
        #expect(view.clear.contains(Double(view.selectionMenu.frame.minY)))
        // It's about what's selected, so it goes when that can't be seen.
        scroll(to: view.rows.height)
        #expect(!isMenuOpen)
    }

    // MARK: - The menus of the selection

    private final class Ran { var names: [String] = [] }

    private func action(_ name: String, _ ran: Ran? = nil) -> CodeAction {
        CodeAction(name: name, symbol: "circle", key: "c") { ran?.names.append(name) }
    }

    private var isMenuOpen: Bool { !view.selectionMenu.isHidden }

    private func drag(_ from: CodePlace, _ to: CodePlace) throws {
        try mouse(.leftMouseDown, try point(from))
        try mouse(.leftMouseDragged, try point(to))
        try mouse(.leftMouseUp, try point(to))
    }

    private func rightClick(_ point: NSPoint) throws -> NSMenu {
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.code.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1))
        return try #require(view.code.menu(for: event))
    }

    private func names(_ menu: NSMenu) -> [String] { menu.items.map(\.title) }

    // With the keyboard it would be over the lines you're about to select.
    @Test func theMenuOpensAfterTheMouseAndNotTheKeyboard() async throws {
        show(try files([100]), actions: CodeActions([action("Comment")]))
        try click(place(3, 2))
        try press("ArrowDown", [.shift], times: 2)
        await waitUntil { moved.last?.1.first?.startLine == 3 }
        #expect(!isMenuOpen)
        try drag(place(5), place(6, 4))
        await waitUntil { isMenuOpen }
        #expect(Double(view.selectionMenu.frame.minY) > view.rows.bottom(try spot(6)))
        try press("ArrowDown", [.shift])
        #expect(!isMenuOpen)
        // Neither a click by itself nor the numbers select anything to have it for.
        try click(place(9, 2))
        await waitUntil { moved.last?.0.line == 9 }
        #expect(!isMenuOpen)
        // Where there's nothing to do but Copy, only the right button has a menu.
        show(try files([100]))
        try drag(place(5), place(6, 4))
        await waitUntil { moved.last?.1.first?.startLine == 5 }
        #expect(!isMenuOpen)
    }

    private func spot(_ line: Int) throws -> CodeRows.Spot {
        try #require(view.rows.spot(of: place(line).linePlace))
    }

    @Test func whatYouChooseClosesTheMenu() async throws {
        let ran = Ran()
        show(try files([100]), actions: CodeActions([action("Comment", ran)]))
        try drag(place(5), place(6, 4))
        await waitUntil { isMenuOpen }
        view.code.pasteboard.clearContents()
        view.choose(view.copyAction)
        #expect(!isMenuOpen)
        expectEqual(view.code.pasteboard.string(forType: .string), "let line5 = 5\nlet ")
        // Drawing the code again doesn't bring it back.
        show(try files([100]), actions: CodeActions([action("Comment", ran)]))
        #expect(!isMenuOpen && !view.selection.isEmpty)
        try drag(place(7), place(8, 4))
        await waitUntil { isMenuOpen }
        #expect(view.closeMenu() && !isMenuOpen)
        #expect(!view.closeMenu() && ran.names.isEmpty)
    }

    // A box that opens there takes its place for good, and where one stands already it never opens.
    @Test func aBoxAtTheLinesClosesTheMenuForGood() async throws {
        let shown = try files([100])
        let all = [action("Comment")]
        show(shown, actions: CodeActions(all))
        try drag(place(5), place(6, 4))
        await waitUntil { isMenuOpen }
        show(shown, actions: CodeActions(all, isCovered: true) { true })
        #expect(!isMenuOpen)
        show(shown, actions: CodeActions(all))
        #expect(!isMenuOpen)
        show(shown, actions: CodeActions(all, isCovered: true) { true })
        try drag(place(5), place(6, 5))
        await waitUntil { moved.last?.1.first?.startLine == 5 }
        show(shown, actions: CodeActions(all))
        #expect(!isMenuOpen)
    }

    @Test func theRightButtonHasTheSameActions() async throws {
        let ran = Ran()
        var said: [LinePlace] = []
        let comment = CodeAction(name: "Comment", symbol: "circle", key: "c") { [heard] in
            ran.names.append("Comment")
            for case .moved(let caret, _) in heard.events { said = [caret] }
        }
        show(try files([100]), actions: CodeActions([comment]))
        try drag(place(5), place(6, 4))
        await waitUntil { isMenuOpen }
        // On what's selected it's about that.
        expectEqual(names(try rightClick(try point(place(5, 3)))), ["Comment", "", "Copy"])
        #expect(!isMenuOpen && copied() == "let line5 = 5\nlet ")
        // Elsewhere it's about the word there, and the page knows that before the action runs.
        let menu = try rightClick(try point(place(12, 5)))
        expectEqual(copied(), "line12")
        menu.performActionForItem(at: 0)
        #expect(ran.names == ["Comment"] && said.first?.line == 12)
        expectEqual(menu.items.map(\.keyEquivalent), ["c", "", "c"])
        expectEqual(menu.items.last?.keyEquivalentModifierMask, .command)
    }

    // On the numbers or a header the actions would be about other lines.
    @Test func besideTheCodeTheRightButtonOnlyCopies() throws {
        show(try files([100]), actions: CodeActions([action("Comment")]))
        let numbers = NSPoint(x: 30, y: try point(place(8)).y)
        let menu = try rightClick(numbers)
        #expect(names(menu) == ["Copy"] && menu.items.first?.isEnabled == false)
        try drag(place(5), place(6, 4))
        expectEqual(names(try rightClick(NSPoint(x: 300, y: 10))), ["Copy"])
        let copy = try rightClick(numbers)
        view.code.pasteboard.clearContents()
        copy.performActionForItem(at: 0)
        expectEqual(view.code.pasteboard.string(forType: .string), "let line5 = 5\nlet ")
        show(try files([100]))
        expectEqual(names(try rightClick(try point(place(5, 3)))), ["Copy"])
    }

    // The + and the numbers are about whole lines.
    @Test func theNumbersSelectLines() async throws {
        show(try files([100]))
        func number(_ line: Int) throws -> NSPoint { NSPoint(x: 30, y: try point(place(line)).y) }
        try mouse(.mouseMoved, try point(place(4)))
        let fourth = try point(place(4))
        #expect(!view.plus.isHidden && view.plus.frame.midY == fourth.y)
        #expect(Double(view.plus.frame.maxX) <= look.gutter)
        try mouse(.leftMouseDown, NSPoint(x: view.plus.frame.midX, y: view.plus.frame.midY))
        try mouse(.leftMouseUp, NSPoint(x: view.plus.frame.midX, y: view.plus.frame.midY))
        await waitUntil {
            heard.events.contains(.pressed(FindingPlace(path: "0", line: 4, side: .right)))
        }
        try mouse(.leftMouseDown, try number(8))
        try mouse(.leftMouseDragged, try number(6))
        try mouse(.leftMouseUp, try number(6))
        expectEqual(copied(), "let line6 = 6\nlet line7 = 7\nlet line8 = 8")
        await waitUntil {
            heard.events.contains(
                .pressed(FindingPlace(path: "0", line: 8, side: .right, startLine: 6)))
        }
        // On a header there's no line to have one.
        try mouse(.mouseMoved, NSPoint(x: 300, y: 10))
        #expect(view.plus.isHidden)
    }

    // MARK: - Copying

    @Test func copyTouchesNothingWithoutASelection() throws {
        show([try edited()])
        view.code.pasteboard.clearContents()
        view.code.pasteboard.setString("mine", forType: .string)
        view.code.copy(nil)
        expectEqual(view.code.pasteboard.string(forType: .string), "mine")
        let item = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        #expect(!view.code.validateUserInterfaceItem(item))
        // All of the file as it is now, not with the old lines in between.
        view.code.selectAll(nil)
        #expect(view.code.validateUserInterfaceItem(item))
        let lines = try #require(copied()).components(separatedBy: "\n")
        #expect(lines.count == 41 && lines[19...20] == ["twenty", "and a half"])
    }

    // MARK: - Find

    // The marks come and go without any other change, and the one you're at stands out.
    @Test func whatFindHasFoundIsMarked() throws {
        let shown = try files([100])
        show(shown)
        let matches = [3, 5].map { LineMatch(at: place($0).linePlace, columns: 4..<8) }
        show(shown, matches: matches, match: matches[1])
        func marks() -> [Int: (found: Int, isNow: Bool)] {
            var marks: [Int: (found: Int, isNow: Bool)] = [:]
            for cell in view.code.subviews.compactMap({ $0 as? CodeCell }) where !cell.isHidden {
                guard let shows = cell.shows, let side = shows.sides.first, !side.found.isEmpty
                else { continue }
                marks[Int(shows.row.new)] = (side.found.count, side.foundNow != nil)
            }
            return marks
        }
        #expect(marks().keys.sorted() == [3, 5] && marks()[5]?.isNow == true)
        expectEqual(marks()[3]?.isNow, false)
        // Going to it puts the caret there, so the arrows go on from it once find is closed.
        show(
            shown, matches: matches, match: matches[0],
            jump: DiffJump(
                to: .lines(FindingPlace(path: "0", line: 3, side: .right)), takesFocus: false))
        #expect(caret == place(3, 4) && marks()[3]?.isNow == true)
        show(shown)
        #expect(marks().isEmpty)
    }

    // MARK: - Closing

    // A view that stays would be a leak in every review somebody opens.
    @Test func aClosedOneIsLetGo() async throws {
        weak var closed: CodeView?
        try autoreleasepool {
            let view = CodeView()
            closed = view
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.show(
                DiffShown(
                    comparison: id, files: try files([100]), header: { AnyView(Text($0)) },
                    card: { AnyView(Text($0)) }),
                jump: nil, size: 12, tell: { _ in })
            window.layoutIfNeeded()
            window.contentView = nil
        }
        await waitUntil { closed == nil }
    }
}
