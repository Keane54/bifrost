import AppKit
import BifrostChatTestSupport
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviewsUI

// The code as the review window fills it: what it tells, what never moves, and that a file has one
// header. The tests look at the views that are there and where they are, not only at the sums.
@Suite("review code", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct CodeViewTests {
    private final class Heard {
        var events: [DiffEvent] = []

        var needs: [String] {
            events.compactMap { event -> String? in
                if case .needs(let path) = event { path } else { nil }
            }
        }
        var drawn: Int {
            events.count { event -> Bool in
                if case .drawn = event { true } else { false }
            }
        }
        var sights: [InSight] {
            events.compactMap { event -> InSight? in
                if case .inSight(let sight) = event { sight } else { nil }
            }
        }
    }

    // A view with a name, for a header or a comment. It's found by where it is, as a person would.
    private struct Named: NSViewRepresentable {
        let name: String
        var click: () -> Void = {}

        final class Named: NSButton {
            var click: () -> Void = {}
            @objc func pressed() { click() }
        }

        func makeNSView(context: Context) -> Named {
            let view = Named(title: name, target: nil, action: #selector(Named.pressed))
            view.target = view
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }

        func updateNSView(_ view: Named, context: Context) { view.click = click }
        func sizeThatFits(_ size: ProposedViewSize, nsView: Named, context: Context) -> CGSize? {
            size.replacingUnspecifiedDimensions()
        }
    }

    // While fingers hold the content past an end, macOS lets it be there. Without fingers it puts
    // it straight back, so in these tests the clip view is told to leave it.
    private final class Clip: NSClipView {
        var isHeld = false
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            isHeld ? proposed : super.constrainBoundsRect(proposed)
        }
    }

    private let held = Clip()
    private let view: CodeView
    private let heard = Heard()
    private let window: NSWindow

    init() {
        UITestApp.prepare()
        view = CodeView(clip: held)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.layoutIfNeeded()
    }

    // MARK: - Making and finding things

    // Files of new lines, or nil for one that's loading.
    private func files(_ lines: [Int?]) throws -> [FileShown] {
        try lines.enumerated().map { index, count in
            FileShown(path: "\(index)", diff: try count.map { try Workspace.diff($0) })
        }
    }

    // Eighty lines with every tenth one changed, some of them too long for one row.
    private func edited() throws -> FileDiff {
        let long = String(repeating: "word ", count: 40)
        let old = (1...80).map { $0 % 7 == 0 ? "\($0) \(long)" : "let line\($0) = \($0)" }
        var new = old
        for line in stride(from: 10, through: 80, by: 10) { new[line - 1] = "let new\(line) = 0" }
        return try #require(
            FileDiff(
                old: old, new: new,
                changes: stride(from: 10, through: 80, by: 10).map {
                    LineChange(old: $0..<($0 + 1), new: $0..<($0 + 1))
                }))
    }

    private func shown(
        _ comparison: UUID, _ files: [FileShown], cards: [CardPlace] = [],
        layout: DiffLayout = .unified, cardHeight: CGFloat = 80,
        click: @escaping (String) -> Void = { _ in }
    ) -> DiffShown {
        DiffShown(
            layout: layout, comparison: comparison, files: files, cards: cards,
            header: { path in
                AnyView(Named(name: "header \(path)", click: { click(path) }))
            },
            card: { id in
                AnyView(
                    TextField("Reply", text: .constant("Half a sentence"))
                        .frame(height: cardHeight).accessibilityLabel(id))
            })
    }

    private func show(_ shown: DiffShown, jump: DiffJump? = nil, size: Double = 12) {
        view.show(shown, jump: jump, size: size) { [heard] in heard.events.append($0) }
        window.layoutIfNeeded()
    }

    private var clip: NSClipView { view.contentView }
    private var top: Double { Double(clip.bounds.minY) }
    private var end: Double { Double(view.code.frame.height - clip.bounds.height) }

    private func scroll(to y: Double) {
        clip.scroll(to: NSPoint(x: 0, y: y))
        view.reflectScrolledClipView(clip)
        window.layoutIfNeeded()
    }

    private func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    // Where the row of a line is in the view, from the cell that draws it.
    private func place(_ line: Int, _ file: String) throws -> Double {
        let cells = view.code.subviews.compactMap { $0 as? CodeCell }.filter { cell in
            guard !cell.isHidden, let row = cell.shows?.row, row.line(.right) == line else {
                return false
            }
            let at = view.rows.spot(at: Double(cell.frame.midY))
            return at.map { view.rows.files[$0.file].path } == file
        }
        let cell = try #require(cells.first, "line \(line) of \(file) isn't there")
        expectEqual(cells.count, 1)
        return Double(cell.frame.minY) - top
    }

    // The headers that can be seen, from the top.
    private func headers() -> [(name: String, frame: NSRect)] {
        all(view).filter {
            !$0.isHiddenOrHasHiddenAncestor
                && $0.identifier?.rawValue.hasPrefix("header") == true
        }.map { (name: $0.identifier?.rawValue ?? "", frame: $0.convert($0.bounds, to: view)) }
            .filter { $0.frame.intersection(view.bounds).height > 0.01 }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    private func right(_ line: Int, _ path: String) -> LinePlace {
        LinePlace(path: path, side: .right, line: line)
    }

    // MARK: - What it tells

    @Test func itAsksForAFileOnceAndSaysWhenItsDrawn() async throws {
        let id = UUID()
        show(shown(id, try files([nil, nil])))
        await waitUntil { heard.needs.count == 2 }
        show(shown(id, try files([nil, nil])))
        expectEqual(heard.drawn, 0)
        show(shown(id, try files([200, nil])))
        await waitUntil { heard.drawn == 1 }
        show(shown(id, try files([200, 200])))
        await waitUntil { heard.sights.last?.heights["0"] ?? 0 > 400 }
        #expect(heard.needs == ["0", "1"] && heard.drawn == 1)
        // Another comparison starts again.
        show(shown(UUID(), try files([nil, nil])))
        await waitUntil { heard.needs.count == 4 }
    }

    // What's in sight is asked for before what's only near.
    @Test func whatYouLookAtComesFirst() async throws {
        let id = UUID()
        show(shown(id, try files(Array(repeating: nil, count: 60))))
        await waitUntil { !heard.needs.isEmpty }
        heard.events = []
        scroll(to: 3000)
        let first = try #require(view.rows.spot(at: top + 40))
        await waitUntil { !heard.needs.isEmpty }
        expectEqual(heard.needs.first, view.rows.files[first.file].path)
    }

    // An approval depends on this one.
    @Test func behindAnotherViewItSaysNothing() async throws {
        let id = UUID()
        view.isHidden = true
        show(shown(id, try files([200])))
        try await Task.sleep(for: .milliseconds(30))
        #expect(heard.events.isEmpty)
        view.isHidden = false
        await waitUntil { heard.drawn == 1 && !heard.sights.isEmpty }
    }

    @Test func scrollingByHandSaysHowFar() async throws {
        show(shown(UUID(), try files([200])))
        scroll(to: 150)
        await waitUntil { heard.sights.reduce(0) { $0 + $1.byHand } == 150 }
        // The header that stands at the top covers its part of the file.
        expectEqual(heard.sights.last?.heights["0"], 500 - view.rows.geometry.look.header)
        // A jump and a pull past an end are no scrolling.
        held.isHeld = true
        show(shown(UUID(), try files([200])), jump: DiffJump(to: .file("0"), takesFocus: false))
        scroll(to: -60)
        await waitUntil { heard.sights.count > 3 }
        expectEqual(heard.sights.reduce(0) { $0 + $1.byHand }, 150)
    }

    @Test func aClickOnANumberIsAboutItsLine() async throws {
        show(
            shown(
                UUID(), [FileShown(path: "0", opened: [1..<80], diff: try edited())],
                layout: .sideBySide)
        )
        func press(_ x: Double, _ line: Int) async throws {
            let y = try place(line, "0") + top + 5
            heard.events = []
            let mouse = MouseDriver(window: window)
            #expect(mouse.down(at: CGPoint(x: x, y: y), in: view.code) === view.code)
            mouse.up(at: CGPoint(x: x, y: y), in: view.code)
            await waitUntil {
                heard.events.contains { if case .pressed = $0 { true } else { false } }
            }
        }
        try await press(20, 10)
        #expect(heard.events.contains(.pressed(FindingPlace(path: "0", line: 10, side: .left))))
        try await press(470, 10)
        #expect(heard.events.contains(.pressed(FindingPlace(path: "0", line: 10, side: .right))))
        // An unchanged line goes by its new side, whichever number it was.
        try await press(20, 11)
        #expect(heard.events.contains(.pressed(FindingPlace(path: "0", line: 11, side: .right))))
    }

    // MARK: - Going somewhere

    @Test func aJumpMovesTheViewOnce() throws {
        let id = UUID()
        let jump = DiffJump(to: .file("1"), takesFocus: true)
        show(shown(id, try files([200, 200])), jump: jump)
        #expect(headers().first?.name == "header 1" && headers().first?.frame.minY == 0)
        #expect(window.firstResponder === view.code)
        scroll(to: 100)
        show(shown(id, try files([200, 201])), jump: jump)
        expectEqual(top, 100)
    }

    @Test func aJumpToALineShowsWhatsRoundIt() async throws {
        let id = UUID()
        let files = try files([200, 200])
        let far = DiffJump(
            to: .lines(FindingPlace(path: "1", line: 90, side: .right)), takesFocus: false)
        show(shown(id, files), jump: far)
        #expect((100...300) ~= (try place(90, "1")))
        await waitUntil {
            heard.events.contains(.moved(caret: right(90, "1"), selection: []))
                && heard.sights.last?.caret == true
        }
        // One that's there to see already moves nothing.
        let before = top
        let near = FindingPlace(path: "1", line: 93, side: .right, startLine: 91)
        show(shown(id, files), jump: DiffJump(to: .lines(near), takesFocus: false))
        expectEqual(top, before)
        await waitUntil { heard.events.contains(.moved(caret: right(93, "1"), selection: [near])) }
        // Scrolled away, it isn't the line a key may act on.
        scroll(to: 0)
        await waitUntil {
            heard.sights.last?.caret == false && heard.sights.last?.selection == false
        }
    }

    // The file has got shorter since. The keys go on in that one, and not from the line you came
    // from.
    @Test func aJumpToALineThatWentStaysInItsFile() async throws {
        let id = UUID()
        let files = try files([20, 20])
        show(
            shown(id, files),
            jump: DiffJump(
                to: .lines(FindingPlace(path: "0", line: 5, side: .right)), takesFocus: false))
        await waitUntil { heard.events.contains(.moved(caret: right(5, "0"), selection: [])) }
        show(
            shown(id, files),
            jump: DiffJump(
                to: .lines(FindingPlace(path: "1", line: 90, side: .right)), takesFocus: false))
        await waitUntil { heard.events.contains(.moved(caret: right(20, "1"), selection: [])) }
    }

    // A jump that comes before the window has a size isn't lost.
    @Test func aJumpWaitsForTheFirstLayout() throws {
        let view = CodeView()
        view.show(
            shown(UUID(), try files([200, 200])), jump: DiffJump(to: .file("1"), takesFocus: false),
            size: 12, tell: { _ in })
        view.setFrameSize(NSSize(width: 700, height: 400))
        view.layoutSubtreeIfNeeded()
        expectEqual(Double(view.contentView.bounds.minY), view.rows.tops[1])
    }

    // MARK: - What never moves

    // Everything that can change above, round and under the line you're reading, in both layouts.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func theLineYouReadStaysWhereItIs(_ layout: DiffLayout) throws {
        let id = UUID()
        var files = [
            FileShown(path: "0"), FileShown(path: "1", diff: try edited()),
            FileShown(path: "2", diff: try edited()), FileShown(path: "3", diff: try edited()),
        ]
        var cards = [CardPlace(id: "above", path: "1", under: right(20, "1"))]
        var layout = layout
        func again() { show(shown(id, files, cards: cards, layout: layout)) }
        again()
        // In the middle of the third file, a few points into a row.
        let spot = try #require(view.rows.spot(of: right(48, "2")))
        scroll(to: view.rows.top(spot) - 43)
        let before = try place(48, "2")
        expectEqual(before, 43)
        func check(_ what: String, _ body: () throws -> Void) throws {
            try body()
            again()
            #expect(abs(try place(48, "2") - before) < 0.01, "\(what)")
        }
        try check("a file above loads") { files[0].diff = try Workspace.diff(300) }
        try check("a comment comes above") {
            cards.append(CardPlace(id: "new", path: "2", under: right(12, "2")))
        }
        try check("a comment above goes") { cards.removeFirst() }
        try check("a gap above opens") { files[1].opened = [1..<80] }
        try check("a gap above in the same file opens") { files[2].opened = [24..<27] }
        try check("a file above folds") { files[1].folded = true }
        try check("a file above opens again") { files[1].folded = false }
        try check("the file above goes") { files.remove(at: 0) }
        try check("one comes back") { files.insert(FileShown(path: "0"), at: 0) }
        try check("the other layout") { layout = layout == .unified ? .sideBySide : .unified }
        try check("and back") { layout = layout == .unified ? .sideBySide : .unified }
        for width in [640.0, 1200, 420, 900] {
            try check("a width of \(width)") {
                window.setContentSize(NSSize(width: width, height: 500))
                window.layoutIfNeeded()
            }
        }
        try check("another height") {
            window.setContentSize(NSSize(width: 900, height: 700))
            window.layoutIfNeeded()
        }
    }

    // A comment above that turns out higher than was thought, on the way up to it.
    @Test func aCommentComesIntoSightWithoutAJerk() throws {
        let cards = (1...12).map { CardPlace(id: "\($0)", path: "0", under: right($0 * 15, "0")) }
        show(shown(UUID(), try files([200]), cards: cards, cardHeight: 300))
        scroll(to: end)
        while top > 0 {
            let row = try #require(
                view.rows.spots((top + 60)..<(top + 400)).first { view.rows[$0].kind == .line })
            let line = try #require(view.rows[row].line(.right))
            let before = try place(line, "0")
            let step = min(40, top)
            scroll(to: top - step)
            #expect(abs(try place(line, "0") - before - step) < 0.01, "line \(line)")
        }
        expectEqual(view.rows.cardHeights.count, 12)
    }

    // The top of a file that loads while you're at it stays at the top, or you'd be sent to the
    // next file past all of its lines.
    @Test(arguments: [0.0, 20, 50])
    func aFileThatLoadsAtTheTopStaysThere(_ past: Double) throws {
        let id = UUID()
        show(
            shown(id, try files([200, nil, 200])), jump: DiffJump(to: .file("1"), takesFocus: false)
        )
        scroll(to: top + past)
        show(shown(id, try files([200, 150, 200])))
        expectEqual(headers().first?.name, "header 1")
        #expect((0...view.rows.geometry.look.header) ~= (try place(1, "1")))
    }

    // What you've just clicked is still under the pointer.
    @Test func whatYouFoldOrOpenStaysUnderThePointer() throws {
        let id = UUID()
        var files = [
            FileShown(path: "0", diff: try edited()), FileShown(path: "1", diff: try edited()),
            FileShown(path: "2", diff: try edited()),
        ]
        show(shown(id, files))
        let jump = DiffJump(
            to: .lines(FindingPlace(path: "1", line: 8, side: .right)), takesFocus: false)
        show(shown(id, files), jump: jump)
        // The line you went to is further down, and the header you click is above it.
        let header = try #require(headers().first { $0.name == "header 1" && $0.frame.minY > 0 })
        files[1].folded = true
        show(shown(id, files))
        #expect(headers().contains { $0.name == header.name && $0.frame.minY == header.frame.minY })
        files[1].folded = false
        show(shown(id, files))
        // Deep in the file its header stands at the top, and there it stays.
        scroll(to: view.rows.tops[1] + 600)
        files[1].folded = true
        show(shown(id, files))
        #expect(headers().first?.name == "header 1" && headers().first?.frame.minY == 0)
    }

    // A box somebody types in keeps its view, and with it the focus and the text, whatever comes.
    @Test func aBoxKeepsItsViewAndTheFocus() throws {
        let id = UUID()
        var files = [FileShown(path: "0"), FileShown(path: "1", diff: try edited())]
        let cards = [CardPlace(id: "draft", path: "1", under: right(12, "1"))]
        var layout = DiffLayout.unified
        func again() { show(shown(id, files, cards: cards, layout: layout)) }
        again()
        func field() -> NSTextField? {
            all(view).compactMap { $0 as? NSTextField }.first { $0.isEditable }
        }
        let box = try #require(field())
        #expect(window.makeFirstResponder(box))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 4, length: 3))
        func check(_ what: String) {
            #expect(field() === box && window.firstResponder === editor, "\(what)")
            expectEqual(editor.selectedRange(), NSRange(location: 4, length: 3), "\(what)")
        }
        files[0].diff = try Workspace.diff(100)
        again()
        check("a file loads above")
        layout = .sideBySide
        again()
        check("another layout")
        window.setContentSize(NSSize(width: 600, height: 500))
        again()
        check("another width")
        scroll(to: end)
        check("scrolled away")
        scroll(to: 0)
        check("and back")
        // The same version in another scope: its lines are loaded again.
        let diff = files[1].diff
        files[1].diff = nil
        again()
        check("its file loads again")
        files[1].diff = diff
        again()
        check("and is there")
        // In a folded file nobody can see what they type.
        files[1].folded = true
        again()
        #expect(window.firstResponder === view.code)
        files[1].folded = false
        again()
        scroll(to: view.rows.tops[1])
        #expect(field() === box)
    }

    // MARK: - What the agent found

    // The purple goes from the first line to the last on the side it's on, and the line at the left
    // doesn't stop at an old one in between. What was added and removed stays as it was.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func theLinesOfAFindingAreMarked(_ layout: DiffLayout) throws {
        let id = UUID()
        let files = [FileShown(path: "0", diff: try edited())]
        let place = FindingPlace(path: "0", line: 20, side: .right, startLine: 18)
        var shown = shown(
            id, files, cards: [CardPlace(id: "found", path: "0", under: right(20, "0"))],
            layout: layout)
        show(shown)
        func sides() -> [CodeCell.Side] {
            view.code.subviews.compactMap { $0 as? CodeCell }.filter { !$0.isHidden }
                .sorted { $0.frame.minY < $1.frame.minY }.flatMap { $0.shows?.sides ?? [] }
        }
        func marked() -> [Int] {
            view.code.subviews.compactMap { $0 as? CodeCell }.filter { !$0.isHidden }.compactMap {
                cell in
                guard let shows = cell.shows, shows.sides.contains(where: { $0.marked == .agent })
                else {
                    return nil
                }
                return shows.row.line(.right)
            }.sorted()
        }
        let changed = sides().map(\.changed)
        #expect(marked().isEmpty)
        shown.agents = [place]
        show(shown)
        expectEqual(marked(), [18, 19, 20])
        // Line 20 has changed, so unified has the old one in between.
        expectEqual(sides().count { $0.stripe == .agent }, (layout == .unified ? 4 : 3))
        #expect(sides().allSatisfy { $0.stripe == nil || $0.side == .right })
        expectEqual(sides().map(\.changed), changed)
        // An old line is only marked on its own side.
        shown.agents = [FindingPlace(path: "0", line: 20, side: .left)]
        show(shown)
        #expect(sides().count { $0.marked != nil } == 1 && sides().count { $0.stripe != nil } == 1)
        expectEqual(sides().first { $0.marked != nil }?.side, (layout == .unified ? .right : .left))
        shown.agents = []
        show(shown)
        #expect(!sides().contains { $0.marked != nil || $0.stripe != nil })
    }

    // A comment has the same in grey, over all of its lines. Two about the same lines are one
    // stripe, what the agent found goes before both, and the lines you're writing about keep the
    // look they have for that.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func theLinesOfACommentAreMarked(_ layout: DiffLayout) throws {
        let files = [FileShown(path: "0", opened: [10..<30], diff: try edited())]
        func place(_ start: Int, _ line: Int, _ side: DiffSide = .right) -> FindingPlace {
            FindingPlace(path: "0", line: line, side: side, startLine: start)
        }
        var shown = shown(UUID(), files, layout: layout)
        // By their new line, or their old one when they're gone.
        func lines(_ part: (CodeCell.Side) -> LineMark?) -> [LineMark: [Int]] {
            let cells = view.code.subviews.compactMap { $0 as? CodeCell }.filter { !$0.isHidden }
                .sorted { $0.frame.minY < $1.frame.minY }
            var found: [LineMark: [Int]] = [:]
            for shows in cells.compactMap(\.shows) {
                guard let line = shows.row.line(.right) ?? shows.row.line(.left) else { continue }
                for mark in Set(shows.sides.compactMap(part)) {
                    // The rows of a long line are one line.
                    if found[mark]?.last != line { found[mark, default: []].append(line) }
                }
            }
            return found
        }
        shown.comments = [place(13, 15), place(11, 14), place(17, 17)]
        show(shown)
        expectEqual(lines(\.marked), [.comment: [11, 12, 13, 14, 15, 17]])
        expectEqual(lines(\.stripe), lines(\.marked))
        shown.agents = [place(12, 13)]
        show(shown)
        expectEqual(lines(\.marked), [.agent: [12, 13], .comment: [11, 14, 15, 17]])
        expectEqual(lines(\.stripe), lines(\.marked))
        shown.picked = [place(11, 14)]
        show(shown)
        expectEqual(lines(\.stripe), [.agent: [12, 13], .comment: [15, 17]])
        // Nothing but the caret moves, and they stay.
        view.refresh()
        expectEqual(lines(\.stripe), [.agent: [12, 13], .comment: [15, 17]])
        // Other rows have them in the same lines.
        (shown.agents, shown.comments, shown.picked) = ([], [place(17, 18)], [])
        shown.files[0].opened = []
        show(shown)
        expectEqual(lines(\.stripe), [.comment: [17, 18]])
    }

    // MARK: - One header for a file

    // Every place from well above the top to well below the end, in both layouts, with files open,
    // folded and short. The user saw a header twice here in the first trial.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func thereIsOnlyEverOneHeaderForAFile(_ layout: DiffLayout) throws {
        held.isHeld = true
        var clicked: [String] = []
        var files = try files([60, 1, 40, 1, 60])
        files[3].folded = true
        show(shown(UUID(), files, layout: layout, click: { clicked.append($0) }))
        let height = view.rows.geometry.look.header
        for y in stride(from: -90, through: end + 90, by: 7) {
            scroll(to: y)
            expectEqual(top, y)
            let headers = headers()
            expectEqual(Set(headers.map(\.name)).count, headers.count, "twice at \(y)")
            // Pulled down, the first one goes along with the code.
            if y <= 0 {
                let first = try #require(headers.first)
                #expect(abs(first.frame.minY + y) < 0.01, "at \(y)")
            }
            // The file at the top always says which one it is.
            let file = try #require(view.rows.file(at: max(0, y)))
            if y < view.rows.tops[file + 1] {
                #expect(headers.contains { $0.name == "header \(file)" }, "none at \(y)")
            }
            for (one, next) in zip(headers, headers.dropFirst()) {
                #expect(next.frame.minY - one.frame.minY >= height - 0.01, "on each other at \(y)")
            }
        }
        // What's pushed out doesn't lie over the bar.
        #expect(view.clipsToBounds)
        // A click reaches the file you see.
        for y in [0, 30, view.rows.tops[2] - 20, view.rows.tops[2] + 3] {
            scroll(to: y)
            let first = try #require(headers().first { $0.frame.minY >= -height / 2 })
            let point = view.convert(NSPoint(x: first.frame.midX, y: first.frame.midY), to: nil)
            let hit = window.contentView?.superview?.hitTest(point) as? NSButton
            clicked = []
            hit?.performClick(nil)
            expectEqual(clicked, [String(first.name.dropFirst(7))], "at \(y)")
        }
    }

    // A panel that folds or a window that gets another size while fingers hold the content.
    @Test func aPullSurvivesAnotherSize() throws {
        held.isHeld = true
        let id = UUID()
        show(shown(id, try files([60, 60])))
        for size in [NSSize(width: 600, height: 500), NSSize(width: 900, height: 700)] {
            scroll(to: -50)
            window.setContentSize(size)
            window.layoutIfNeeded()
            expectEqual(top, -50)
            scroll(to: end + 50)
            window.setContentSize(NSSize(width: 900, height: 500))
            window.layoutIfNeeded()
            #expect(abs(top - end - 50) < 0.01)
        }
        scroll(to: -50)
        show(shown(id, try files([80, 60])))
        expectEqual(top, -50)
    }

    // MARK: - What's drawn

    // Each row on the screen has its cell with its text, at its place, and no other.
    @Test(arguments: [DiffLayout.unified, .sideBySide])
    func whatYouSeeIsWhatThereIs(_ layout: DiffLayout) throws {
        let files = [
            FileShown(path: "0", diff: try edited()), FileShown(path: "1", diff: try edited()),
        ]
        show(shown(UUID(), files, layout: layout))
        for y in [0, 333, view.rows.tops[1] - 100, end] {
            scroll(to: y)
            for spot in view.rows.spots(top..<(top + 500)) where view.rows[spot].kind == .line {
                let row = view.rows[spot]
                let cell = try #require(
                    view.code.subviews.compactMap { $0 as? CodeCell }.first {
                        !$0.isHidden && Double($0.frame.minY) == view.rows.top(spot)
                    })
                expectEqual(cell.shows?.row, row)
                expectEqual(Double(cell.frame.height), view.rows.bottom(spot) - view.rows.top(spot))
                let side: DiffSide = row.new == 0 ? .left : .right
                let line = try #require(row.line(side))
                let text = files[spot.file].diff?.line(line, side)
                expectEqual(cell.shows?.sides.last?.text?.rows.map(\.text).joined(), text)
            }
        }
    }
}
