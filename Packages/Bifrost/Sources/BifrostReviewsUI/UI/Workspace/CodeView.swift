// The code of a review as it's scrolled and drawn (docs/behaviour/review-code.md).
// CodeRows knows where every row is, and this view makes the ones near the screen, keeps the line
// you're reading where it is through every change, and says what can be seen.
//
// It puts the rows in place itself instead of asking an NSTableView, which takes 3.5 seconds to be
// told where a million rows are and guesses until then, so the lines would drift.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
final class CodeView: NSScrollView {
    static let identifier = NSUserInterfaceItemIdentifier("review-code")

    let code = CodeDocument()
    private(set) var rows = CodeRows(geometry: CodeGeometry(size: 12, layout: .unified, width: 0))
    private(set) var shown: DiffShown?
    // The caret and what's selected (CodeView+Text.swift does everything about them).
    var selection = CodeSelection()
    // The rows from the first to the last line of each thing the agent found.
    private var agentRows: [(rows: ClosedRange<CodeRows.Spot>, place: FindingPlace)] = []
    // What's selected, from top to bottom, as it's drawn now.
    var part: CodeSelection.Part?
    var caretSpot: CodeRows.Spot?
    // Where the caret is may be another line by now, as another comparison has come. Once its lines
    // are there it's settled, and until there's a caret at all as well.
    var isUnsettled = true
    // What the caret's line said before that.
    var lineBefore: String?
    // What you were reading before that. It stays the thing to hold on to until then, as the files
    // are all loaded again.
    private var held: Anchor?
    var arriving: Arrival?
    // The caret is macOS's own, so it blinks and shows the input language as it does anywhere.
    let caretView = NSTextInsertionIndicator()
    let plus = PlusMark()
    let selectionMenu = HostedRow(rootView: AnyView(EmptyView()))
    private let foot = HostedRow(rootView: AnyView(EmptyView()))
    private(set) var actions = CodeActions()
    private(set) var menuSize = NSSize.zero
    var drag: Drag?
    private var found: [LinePlace: [Range<Int>]] = [:]

    private var tell: (DiffEvent) -> Void = { _ in }
    private var size = 12.0
    private var jump: DiffJump?
    private var lastJump: UUID?
    // Where the last jump led, until all of it has been brought into sight.
    private var landing: Landing?
    // What you selected with the pointer and haven't done anything with, so its menu is open. With
    // the keyboard it would be over the lines you're about to select, and what a jump to a box
    // selects would have it over that box.
    var menuFor: CodeSelection.Mark?
    private var drawn: UUID?
    // The files it's asked for in this comparison and hasn't got yet.
    private var asked: Set<String> = []
    // Above 0 while this view changes or scrolls itself, so none of it counts as a person's doing.
    private var changing = 0
    private var lastTop = 0.0

    private var lines: [CodeRows.Spot: CodeCell] = [:]
    private var gaps: [CodeRows.Spot: GapRow] = [:]
    private var notes: [CodeRows.Spot: HostedRow] = [:]
    // Views that are out of sight, to be used again. They stay where they are and are only hidden,
    // as putting a SwiftUI view into a window takes most of the time a new one does.
    private var spareLines: [CodeCell] = []
    private var spareGaps: [GapRow] = []
    private var spareHeaders: [HostedRow] = []
    private var spareNotes: [HostedRow] = []
    // By path. A file has one header, ever: once it would leave at the top it's lifted out of the
    // code and stands over it, and it goes back when its own place comes into view.
    private var headers: [String: HostedRow] = [:]
    // By ID, as long as the page has them, with what's typed in them.
    private var cards: [String: HostedRow] = [:]
    // The comments whose height may have changed.
    private var resized: Set<String> = []
    private var texts: [Text: DrawnText] = [:]
    // The words that differ, which take longer to find than to draw.
    private var words: [LinePlace: [Range<Int>]] = [:]

    private struct Text: Hashable {
        var place: LinePlace
        var piece: Int32
    }

    // How many lines are kept ready to draw. A screen has about a hundred.
    private static let mostTexts = 2000

    // A test brings a clip view that can be held past an end, as fingers do.
    init(clip: NSClipView = NSClipView()) {
        super.init(frame: .zero)
        contentView = clip
        code.identifier = Self.identifier
        code.setAccessibilityLabel("Code")
        code.owner = self
        foot.sizingOptions = []
        for view in [caretView, plus, selectionMenu, foot] {
            view.isHidden = true
            code.addSubview(view)
        }
        documentView = code
        hasVerticalScroller = true
        backgroundColor = CodeLook.background
        automaticallyAdjustsContentInsets = false
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
            object: contentView)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyWindowChanged), name: name, object: nil)
        }
    }

    @objc private func keyWindowChanged(_ note: Notification) {
        if let window, note.object as? NSWindow === window { refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - What it's given

    func show(
        _ new: DiffShown, jump: DiffJump?, size: Double, tell: @escaping (DiffEvent) -> Void
    ) {
        self.tell = tell
        self.size = size
        self.jump = jump
        if new.comparison != shown?.comparison { (asked, landing) = ([], nil) }
        for file in new.files where file.diff != nil || file.folded { asked.remove(file.path) }
        let hand = handled(new)
        if new.comparison != shown?.comparison, !isUnsettled { held = reading() }
        doubtCaret(new)
        let carried = new.layout == shown?.layout ? nil : selection.carried(codeLines)
        if new.matches != shown?.matches {
            found = Dictionary(grouping: new.matches, by: \.at).mapValues { $0.map(\.columns) }
        }
        shown = new
        take(new.actions)
        if let content = new.foot { foot.rootView = content }
        change(holding: hand) {
            let hasChanged = update()
            if let carried {
                selection = carried
                selection.settle(codeLines)
            }
            return hasChanged
        }
        follow()
        land()
        arrive()
        refresh()
        look(byHand: 0)
    }

    // The view is only made again when what it shows is something else, as that takes a while.
    private func take(_ new: CodeActions) {
        // A box has opened there, and it's done with once that closes.
        if new.isCovered { menuFor = nil }
        let isSame = menuSize != .zero && new.all.map(\.id) == actions.all.map(\.id)
        actions = new
        guard !isSame else { return }
        selectionMenu.rootView = AnyView(
            SelectionMenu(actions: new.all, copy: copyAction) { [weak self] in self?.choose($0) })
        menuSize = selectionMenu.fittingSize
    }

    // true when any row has changed.
    private func update() -> Bool {
        // Without a width there's no height for a row. The first layout brings it.
        guard let shown, contentView.bounds.width > 0 else { return false }
        let geometry = CodeGeometry(
            size: size, layout: shown.layout, width: Double(contentView.bounds.width))
        guard rows.show(shown.files, cards: shown.cards, geometry: geometry) else { return false }
        (texts, words) = ([:], [:])
        let paths = Set(shown.files.map(\.path))
        for (path, view) in headers where !paths.contains(path) {
            view.removeFromSuperview()
            headers[path] = nil
        }
        let ids = Set(shown.cards.map(\.id))
        for (id, view) in cards where !ids.contains(id) {
            // A comment that's done gives the keyboard back.
            if hasFocus(view) { window?.makeFirstResponder(code) }
            view.removeFromSuperview()
            cards[id] = nil
        }
        // Another width or neighbour can give them another height.
        resized.formUnion(cards.keys)
        selection.fit(codeLines)
        return true
    }

    // What you've just folded or opened with the pointer stays under it.
    private func handled(_ new: DiffShown) -> Anchor? {
        guard let old = shown, !rows.files.isEmpty else { return nil }
        let before = Dictionary(
            old.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for file in new.files {
            guard let was = before[file.path], let at = rows.file(file.path) else { continue }
            if was.folded != file.folded, rows.tops[at + 1] - top > covered, rows.tops[at] < bottom
            {
                return Anchor(at: .header(file.path), below: max(0, rows.tops[at] - top))
            }
            if file.opened.count > was.opened.count, let lines = file.opened.last {
                let place = LinePlace(path: file.path, side: .right, line: lines.lowerBound)
                guard let spot = rows.spot(of: place), rows.top(spot) >= top + covered,
                    rows.top(spot) < bottom
                else { continue }
                return Anchor(at: .line(place, piece: 0), below: rows.top(spot) - top)
            }
        }
        return nil
    }

    // MARK: - Where it is

    var top: Double { Double(contentView.bounds.minY) }
    var bottom: Double { Double(contentView.bounds.maxY) }
    private var furthest: Double { max(0, rows.height - Double(contentView.bounds.height)) }

    // How far it's pulled past the top (below 0) or the end (above 0), as fingers can.
    private var pull: Double { top < 0 ? top : max(0, top - furthest) }

    // How much of the view the header at the top covers.
    var covered: Double {
        standing.map { max(0, Double($0.frame.maxY - contentView.frame.minY)) } ?? 0
    }

    private var standing: HostedRow? { standingPath.flatMap { headers[$0] } }
    private var standingPath: String?

    // The line the caret's on, as the window knows it.
    var caret: LinePlace? {
        selection.caret.map { codeLines.linePlace($0) }
    }

    // Something in the code and how far below the top of the view it is.
    private struct Anchor {
        enum Place {
            case header(String)
            case line(LinePlace, piece: Int)
            case card(String)
            // The first thing under the header, such as "Loading".
            case start(String)
        }

        var at: Place
        var below: Double
    }

    // What you're reading: the box you're typing in or the line you went to while they're in sight,
    // and otherwise the first whole row.
    private func reading() -> Anchor? {
        if isUnsettled, let held { return held }
        if let id = typing, let spot = spot(ofCard: id), isInSight(spot) {
            return Anchor(at: .card(id), below: rows.top(spot) - top)
        }
        if let caret, let spot = rows.spot(of: caret), rows[spot].kind == .line, isInSight(spot) {
            return Anchor(at: .line(caret, piece: 0), below: rows.top(spot) - top)
        }
        let edge = top + covered
        guard var spot = rows.spot(at: max(0, edge)) else { return nil }
        // A file that's loading keeps its place even when only a part of that can be seen. Its
        // lines belong there, and by the next row you'd be sent past all of them.
        if rows[spot].kind != .loading, rows.top(spot) < edge - 0.01, let next = rows.after(spot),
            rows.top(next) < bottom
        {
            spot = next
        }
        return anchor(spot)
    }

    // What can be seen under the header at the top.
    var clear: Range<Double> {
        let start = max(0, top) + covered
        return start..<max(start, bottom)
    }

    private func anchor(_ spot: CodeRows.Spot) -> Anchor {
        let (row, path) = (rows[spot], rows.files[spot.file].path)
        let place: Anchor.Place =
            switch row.kind {
            case .header: .header(path)
            case .card: .card(rows.files[spot.file].cards[Int(row.number)].id)
            case .loading, .message: .start(path)
            case .gap:
                .line(
                    LinePlace(path: path, side: .right, line: row.hidden.lowerBound), piece: 0)
            case .line:
                row.place(in: path).map { .line($0, piece: Int(row.number)) } ?? .header(path)
            }
        return Anchor(at: place, below: rows.top(spot) - top)
    }

    // Where the anchor's row is now. A line that's gone gives the nearest one, one in a folded file
    // its header, and nil means that the file is gone.
    private func find(_ anchor: Anchor) -> (top: Double, below: Double)? {
        let path: String
        switch anchor.at {
        case .header(let own): path = own
        case .start(let own):
            path = own
            if let file = rows.file(own),
                let row = rows.files[file].rows.firstIndex(where: {
                    $0.kind != .header && $0.kind != .card
                })
            {
                let isThere = rows.files[file].rows[row].kind != .loading
                // The first lines come out from under the header.
                return (
                    rows.top(CodeRows.Spot(file: file, row: row)),
                    isThere ? max(anchor.below, rows.geometry.look.header) : anchor.below
                )
            }
        case .line(let place, let piece):
            path = place.path
            if let spot = rows.spot(of: place, piece: piece) {
                return (rows.top(spot), anchor.below)
            }
        case .card(let id):
            guard let card = shown?.cards.first(where: { $0.id == id }) else { return nil }
            path = card.path
            if let spot = spot(ofCard: id) { return (rows.top(spot), anchor.below) }
        }
        // While it loads again, the file is at the top. Any lower, its lines could be out of sight.
        let below = isUnsettled && held != nil ? 0 : max(0, anchor.below)
        return rows.file(path).map { (rows.tops[$0], below) }
    }

    private func spot(ofCard id: String) -> CodeRows.Spot? {
        for (file, own) in rows.files.enumerated() {
            guard let card = own.cards.firstIndex(where: { $0.id == id }) else { continue }
            return own.rows.firstIndex { $0.kind == .card && Int($0.number) == card }.map {
                CodeRows.Spot(file: file, row: $0)
            }
        }
        return nil
    }

    // The first lines of the card can be read. It's what a jump to the line above it leaves room
    // for.
    func showsStart(ofCard id: String) -> Bool {
        guard let spot = spot(ofCard: id), isInSight(spot) else { return false }
        return min(rows.bottom(spot), rows.top(spot) + 3 * rows.geometry.look.row) <= bottom
    }

    func bringUp(card id: String) {
        guard spot(ofCard: id) != nil else { return }
        let below = (Double(contentView.bounds.height) / 3).rounded()
        change(holding: Anchor(at: .card(id), below: below))
        look(byHand: 0)
    }

    // The comment that has the keyboard.
    private var typing: String? {
        guard let view = window?.firstResponder as? NSView, view.isDescendant(of: code) else {
            return nil
        }
        return cards.first { view.isDescendant(of: $0.value) }?.key
    }

    private func isInSight(_ spot: CodeRows.Spot) -> Bool {
        rows.top(spot) >= top + covered - 0.01 && rows.top(spot) < bottom - 1
    }

    // MARK: - Changing it

    // The one way to change the rows or their heights. What you're reading is in the same place
    // afterwards, and so is a pull past an end, which the system lets go of when the fingers do.
    // body says whether there was anything to change.
    private func change(holding hand: Anchor? = nil, _ body: () -> Bool = { true }) {
        let (anchor, pulled) = (hand ?? reading(), pull)
        // The files after the one you're in, for when that one goes.
        let next = rows.file(at: top + covered).map { rows.files[$0...].map(\.path) } ?? []
        changing += 1
        defer { changing -= 1 }
        guard body() else { return }
        sizeCode()
        func hold() {
            if pulled != 0 {
                set(top: pulled < 0 ? pulled : furthest + pulled)
            } else if let anchor, let place = find(anchor) {
                scroll(to: place.top - place.below)
            } else if let file = next.lazy.compactMap({ self.rows.file($0) }).first {
                scroll(to: rows.tops[file])
            } else {
                scroll(to: top)
            }
        }
        hold()
        // A comment that's now in sight gets its real height, and that moves what's under it.
        for _ in 0..<5 where measureCards(near: visible) {
            sizeCode()
            hold()
        }
        lay(visible, isNew: true)
        lastTop = top
    }

    private func sizeCode() {
        let size = NSSize(
            width: contentView.bounds.width,
            height: max(CGFloat(rows.height), contentView.bounds.height))
        if code.frame.size != size { code.setFrameSize(size) }
    }

    private func scroll(to y: Double) { set(top: max(0, min(y, furthest))) }

    private func set(top y: Double) {
        guard y != top else { return }
        contentView.setBoundsOrigin(NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }

    override func tile() {
        // A new height may already have let go of the pull once it's tiled.
        let (pulled, was) = (pull, contentView.bounds.size)
        super.tile()
        guard changing == 0, contentView.bounds.size != was, contentView.bounds.width > 0 else {
            return
        }
        if contentView.bounds.width != was.width {
            // The rows still know where all of it was.
            if pulled != 0 { set(top: pulled < 0 ? pulled : furthest + pulled) }
            change { update() }
            follow()
            land()
        } else {
            changing += 1
            sizeCode()
            if pulled != 0 { set(top: pulled < 0 ? pulled : furthest + pulled) }
            lay(visible)
            changing -= 1
        }
        look(byHand: 0)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        look(byHand: 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        look(byHand: 0)
    }

    @objc private func boundsChanged(_ note: Notification) {
        guard changing == 0 else { return }
        // The content being pulled past an end is no reading.
        let now = max(0, min(top, furthest))
        let byHand = now - max(0, min(lastTop, furthest))
        if hasUnmeasuredCard(near: visible) { change() } else { lay(visible) }
        lastTop = top
        look(byHand: byHand)
    }

    // MARK: - Going somewhere

    // Goes where the page asked to, once, and only when there are rows to go to.
    private func follow() {
        guard let jump, jump.id != lastJump, contentView.bounds.width > 0 else { return }
        lastJump = jump.id
        go(to: jump)
    }

    // The lines you went to, and what you want to see under them.
    private struct Landing {
        var place: FindingPlace
        var card: String
    }

    // Brings all of it into sight once it's there, as a box can come later than its lines do.
    private func land() {
        guard let landing, let card = spot(ofCard: landing.card), contentView.bounds.height > 0
        else { return }
        self.landing = nil
        // It may just have been opened, and its view doesn't know that before the next drawing.
        if let view = cards[landing.card], let spot = view.spot {
            fit(view, landing.card, rows.geometry.width, spot)
        }
        resized.insert(landing.card)
        // Each step can bring another box into sight, with a height nobody knew.
        for _ in 0..<5 {
            let new = self.top(for: card, under: landing.place)
            let below = rows.top(card) - max(0, min(new, furthest))
            let before = top
            change(holding: Anchor(at: .card(landing.card), below: below))
            if abs(top - before) < 0.5 { break }
        }
    }

    // Where the top of the view goes for a box to be whole, with its lines above it. When that's
    // too much, the box goes before the lines, and one that's too high itself shows from its start.
    private func top(for card: CodeRows.Spot, under place: FindingPlace) -> Double {
        let (row, header) = (rows.geometry.look.row, rows.geometry.look.header)
        let height = Double(contentView.bounds.height)
        let room = height - header
        let (start, end) = (rows.top(card), rows.bottom(card))
        let first = LinePlace(
            path: place.path, side: place.side, line: place.startLine ?? place.line)
        let lines = rows.spot(of: first).map(rows.top) ?? start
        let from = lines < start && end - lines <= room ? lines : start - row
        guard end - from <= room else { return max(min(lines, start), start - 3 * row) - header }
        // Near an edge it's easily missed, so it gets some air when there's any.
        let air = min(3 * row, (room - (end - from)) / 2)
        let (highest, lowest) = (end + air - height, from - header - air)
        if (highest - 0.5...lowest + 0.5).contains(top) { return top }
        return min(max(start - row - (height / 3).rounded(), highest), lowest)
    }

    private func go(to jump: DiffJump) {
        (held, landing) = (nil, nil)
        switch jump.to {
        case .file(let path):
            if rows.file(path) != nil {
                change(holding: Anchor(at: .header(path), below: 0))
                putCaret(atStartOf: path)
            }
        case .lines(let place):
            let line = LinePlace(path: place.path, side: place.side, line: place.line)
            guard let spot = rows.spot(of: line) else { break }
            putCaret(on: place)
            landing = jump.card.map { Landing(place: place, card: $0) }
            closeMenu()
            // Near an edge it's easily missed, so then it goes to where there's code round it.
            let slack = min(3 * rows.geometry.look.row, Double(contentView.bounds.height) / 4)
            let isClear =
                rows.top(spot) >= top + rows.geometry.look.header + slack
                && rows.bottom(spot) <= bottom - slack
            let below =
                isClear
                ? rows.top(spot) - top : (Double(contentView.bounds.height) / 3).rounded()
            change(holding: Anchor(at: .line(line, piece: 0), below: below))
            sayMoved()
        }
        if jump.takesFocus { window?.makeFirstResponder(code) }
    }

    // Scrolls by itself, for the caret or a page of it.
    func go(to y: Double) {
        guard max(0, min(y, furthest)) != top else { return }
        changing += 1
        scroll(to: y)
        changing -= 1
        if hasUnmeasuredCard(near: visible) { change() } else { lay(visible) }
        lastTop = top
        look(byHand: 0)
    }

    // MARK: - What can be seen

    private var visible: Range<Double> { max(0, top)..<max(0, top, bottom) }

    private func look(byHand: Double) {
        // Behind another view nobody sees it, and it looks again once it's back.
        guard let shown, changing == 0, window != nil, !isHiddenOrHasHiddenAncestor,
            contentView.bounds.height > 0, contentView.bounds.width > 0, !rows.files.isEmpty
        else { return }
        let clear = clear
        if byHand != 0 { (arriving, held, landing) = (nil, nil, nil) }
        var heights: [String: Double] = [:]
        var near: [Int] = []
        let screen = Double(contentView.bounds.height)
        let first = rows.file(at: visible.lowerBound - screen) ?? 0
        for file in first..<rows.files.count {
            let (start, end) = (rows.tops[file], rows.tops[file + 1])
            guard start < visible.upperBound + screen else { break }
            near.append(file)
            let seen = min(end, clear.upperBound) - max(start, clear.lowerBound)
            if seen > 0 { heights[rows.files[file].path] = seen }
        }
        later(
            .inSight(
                InSight(
                    heights: heights, byHand: byHand,
                    caret: isCaretInSight, selection: isSelectionInSight)))
        // What you're looking at first, then what's round it.
        for file in near.filter({ heights[rows.files[$0].path] != nil }) + near {
            let file = rows.files[file].shown
            guard file.diff == nil, !file.folded, asked.insert(file.path).inserted else { continue }
            later(.needs(path: file.path))
        }
        // A file that's folded or has nothing to draw is there too, only a loading one isn't.
        guard drawn != shown.comparison || isUnsettled,
            !rows.spots(visible).contains(where: { rows[$0].kind == .loading })
        else { return }
        if isUnsettled { settleCaret(heights) }
        held = nil
        if drawn != shown.comparison {
            drawn = shown.comparison
            later(.drawn(comparison: shown.comparison))
        }
    }

    // The page changes on these, and SwiftUI may be in the middle of an update or a layout.
    func later(_ event: DiffEvent) {
        Task { [weak self] in self?.tell(event) }
    }

    // Only for what a click of yours does, as nothing is being drawn then.
    func say(_ event: DiffEvent) { tell(event) }

    // MARK: - The views of the rows

    // Makes the rows between two heights, and puts away the ones that are far from them. isNew: the
    // rows have changed, so the ones that are there already are filled again.
    private func lay(_ range: Range<Double>, isNew: Bool = false) {
        if isNew {
            findMarks()
            findAgentRows()
        }
        var spots = Set(rows.spots(range))
        // macOS has rows drawn ahead of a scroll, and those stay.
        let ahead = code.preparedContentRect
        if ahead.minY < range.upperBound, ahead.maxY > range.lowerBound {
            spots.formUnion(rows.spots(max(0, ahead.minY)..<max(0, ahead.maxY)))
        }
        for (spot, cell) in lines where !spots.contains(spot) || rows[spot].kind != .line {
            lines[spot] = nil
            cell.isHidden = true
            spareLines.append(cell)
        }
        for (spot, gap) in gaps where !spots.contains(spot) || rows[spot].kind != .gap {
            gaps[spot] = nil
            gap.isHidden = true
            spareGaps.append(gap)
        }
        var kept: Set<ObjectIdentifier> = []
        for spot in spots {
            if let view = place(spot, isNew: isNew) { kept.insert(ObjectIdentifier(view)) }
        }
        if let path = path(standingAt: top) {
            stand(path)
            if let standing { kept.insert(ObjectIdentifier(standing)) }
        } else {
            standingPath = nil
        }
        putAway(except: kept)
        placeFoot()
        if isNew { placeCaret() }
        placeMenu()
    }

    private func placeFoot() {
        let top = rows.tops.last ?? 0
        foot.isHidden = shown?.foot == nil || rows.files.isEmpty || top > bottom
        guard !foot.isHidden else { return }
        let frame = NSRect(
            x: 0, y: top, width: rows.geometry.width, height: rows.geometry.look.foot)
        if foot.frame != frame { foot.frame = frame }
    }

    // The lines that are there are filled again, after the caret, the selection or a match changed.
    func refresh() {
        // In the middle of a change the rows aren't what's drawn, and the change ends with this.
        guard changing == 0 else { return }
        findMarks()
        findAgentRows()
        for (spot, cell) in lines {
            cell.shows = shows(spot)
        }
        placeCaret()
        placeMenu()
    }

    func prepared() {
        if changing == 0 { lay(visible) }
    }

    private func putAway(except kept: Set<ObjectIdentifier>) {
        for (spot, view) in notes where !kept.contains(ObjectIdentifier(view)) {
            view.isHidden = true
            notes[spot] = nil
            spareNotes.append(view)
        }
        for (path, view) in headers where !kept.contains(ObjectIdentifier(view)) {
            if hasFocus(view), let file = rows.file(path) {
                keep(view, at: rows.tops[file])
            } else {
                view.isHidden = true
                headers[path] = nil
                spareHeaders.append(view)
            }
        }
        for (id, view) in cards where !kept.contains(ObjectIdentifier(view)) {
            guard view.superview != nil else { continue }
            if hasFocus(view), let spot = spot(ofCard: id) {
                keep(view, at: rows.top(spot))
            } else {
                // In a folded file it can't be seen, so what's typed next is a key of the window.
                if hasFocus(view) { window?.makeFirstResponder(code) }
                view.removeFromSuperview()
            }
        }
    }

    // A box that's being typed in stays in the window when it's scrolled away, or the next letter
    // would go somewhere else.
    private func keep(_ view: NSView, at y: Double) {
        if view.superview !== code {
            put(view, in: code, NSRect(origin: NSPoint(x: 0, y: y), size: view.frame.size))
        } else if Double(view.frame.minY) != y {
            view.setFrameOrigin(NSPoint(x: view.frame.minX, y: y))
        }
    }

    func hasFocus(_ view: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    private func place(_ spot: CodeRows.Spot, isNew: Bool) -> NSView? {
        if !isNew, lines[spot] != nil || gaps[spot] != nil { return nil }
        if !isNew, let view = notes[spot] { return view }
        let (row, file) = (rows[spot], rows.files[spot.file])
        let (y, height) = (rows.top(spot), rows.bottom(spot) - rows.top(spot))
        let whole = NSRect(x: 0, y: y, width: rows.geometry.width, height: height)
        switch row.kind {
        case .line:
            let cell = lines[spot] ?? spareLines.popLast() ?? CodeCell()
            lines[spot] = cell
            if cell.superview == nil { code.addSubview(cell, positioned: .below, relativeTo: nil) }
            cell.isHidden = false
            if cell.frame != whole { cell.frame = whole }
            cell.shows = shows(spot)
            return nil
        case .header:
            // The one that stands at the top is placed by stand().
            guard path(standingAt: top) != file.path else { return nil }
            let view = header(file.path)
            put(view, in: code, whole)
            return view
        case .card:
            let card = file.cards[Int(row.number)]
            let view = self.card(card.id, at: spot)
            put(view, in: code, whole)
            return view
        case .gap:
            let gap = gaps[spot] ?? spareGaps.popLast() ?? GapRow()
            gaps[spot] = gap
            let (path, lines) = (file.path, row.hidden)
            gap.show(
                lines.count, rows.geometry.look,
                heading: file.shown.diff?.heading(under: lines.upperBound),
                hasTop: file.rows[spot.row - 1].kind == .line)
            gap.open = { [weak self] in self?.later(.open(path: path, lines: lines)) }
            gap.isHidden = false
            put(gap, in: code, whole)
            return nil
        case .loading, .message:
            let view =
                notes[spot] ?? spareNotes.popLast() ?? HostedRow(rootView: AnyView(EmptyView()))
            notes[spot] = view
            let text =
                row.kind == .loading
                ? "Loading\u{2026}" : file.shown.diff.map(DiffNote.text) ?? ""
            view.rootView = AnyView(
                DiffNote(text: text).overlay(alignment: .bottom) { HairLine() })
            put(view, in: code, whole)
            return view
        }
    }

    private func put(_ view: NSView, in parent: NSView, _ frame: NSRect) {
        if view.superview !== parent {
            // It goes from the code to the top or back, and a button in it keeps the focus.
            let focus = hasFocus(view) ? window?.firstResponder : nil
            if parent === self {
                addSubview(view, positioned: .above, relativeTo: contentView)
            } else {
                // The caret and the menu are over everything in the code.
                parent.addSubview(view, positioned: .below, relativeTo: nil)
            }
            if let focus { window?.makeFirstResponder(focus) }
        }
        if view.frame != frame { view.frame = frame }
        if view.isHidden { view.isHidden = false }
    }

    // MARK: Headers

    // The file whose header has gone past the top while something of the file is still there. While
    // it's pulled down past the top there's none, and the header goes along with the code.
    private func path(standingAt y: Double) -> String? {
        guard y > 0, let file = rows.file(at: y), rows.tops[file] < y, rows.tops[file + 1] > y
        else { return nil }
        return rows.files[file].path
    }

    // Puts the header at the top, or a little higher when the next one pushes it out.
    private func stand(_ path: String) {
        guard let file = rows.file(path) else { return }
        standingPath = path
        let height = rows.geometry.look.header
        let pushed = min(0, rows.tops[file + 1] - top - height)
        put(
            header(path), in: self,
            NSRect(
                x: contentView.frame.minX, y: contentView.frame.minY + pushed,
                width: rows.geometry.width, height: height))
    }

    private func header(_ path: String) -> HostedRow {
        if let view = headers[path] { return view }
        // A view that was another file's starts again, so nothing of that one is left in it.
        let content = AnyView((shown?.header(path) ?? AnyView(EmptyView())).id(path))
        let view = spareHeaders.popLast() ?? HostedRow(rootView: content)
        view.rootView = content
        // It gets its size from the code and has none of its own.
        view.sizingOptions = []
        headers[path] = view
        return view
    }

    // MARK: Comments

    private func card(_ id: String, at spot: CodeRows.Spot) -> HostedRow {
        let own = rows.files[spot.file].rows
        let before = own[spot.row - 1].kind
        let geometry = rows.geometry
        let isNewSide =
            geometry.isSideBySide
            && rows.files[spot.file].cards
                .contains { $0.id == id && $0.under?.side == .right }
        let place = CardSpot(
            column: geometry.look.column,
            stripe: isNewSide ? geometry.side(.right).lowerBound + geometry.look.column : nil,
            hasTop: before == .line || before == .card,
            hasBottom: spot.row + 1 == own.count || own[spot.row + 1].kind != .card)
        let width = rows.geometry.width
        if let view = cards[id] {
            if view.frame.width != width || view.spot != place { fit(view, id, width, place) }
            return view
        }
        let view = HostedRow(rootView: AnyView(EmptyView()))
        fit(view, id, width, place)
        cards[id] = view
        view.onResize = { [weak self] in
            self?.resized.insert(id)
            self?.code.needsLayout = true
        }
        return view
    }

    private func fit(_ view: HostedRow, _ id: String, _ width: Double, _ spot: CardSpot) {
        guard let card = shown?.card(id) else { return }
        view.rootView = AnyView(
            card.environment(\.cardSpot, spot).frame(width: width, alignment: .leading))
        view.frame.size.width = width
        view.spot = spot
    }

    private func placedCards(
        near range: Range<Double>
    ) -> [(card: CardPlace, spot: CodeRows.Spot)] {
        guard shown?.cards.isEmpty == false else { return [] }
        return rows.spots(range).compactMap { spot in
            let row = rows[spot]
            guard row.kind == .card else { return nil }
            return (rows.files[spot.file].cards[Int(row.number)], spot)
        }
    }

    private func needsMeasuring(_ card: CardPlace) -> Bool {
        rows.cardHeights[card.id] == nil || resized.contains(card.id)
    }

    private func hasUnmeasuredCard(near range: Range<Double>) -> Bool {
        placedCards(near: range).contains { needsMeasuring($0.card) }
    }

    // true when a height has changed.
    private func measureCards(near range: Range<Double>) -> Bool {
        var heights: [String: Double] = [:]
        for (card, spot) in placedCards(near: range) where needsMeasuring(card) {
            let view = self.card(card.id, at: spot)
            let height = max(1, Double(view.fittingSize.height).rounded(.up))
            resized.remove(card.id)
            if rows.cardHeights[card.id] != height { heights[card.id] = height }
        }
        guard !heights.isEmpty else { return false }
        rows.set(cards: heights)
        return true
    }

    // Somebody typed another line into a box.
    func fitCards() {
        guard changing == 0, !resized.isEmpty, hasUnmeasuredCard(near: visible) else { return }
        change()
        look(byHand: 0)
    }

    // MARK: Lines

    private func shows(_ spot: CodeRows.Spot) -> CodeCell.Shows {
        let (row, file, geometry) = (rows[spot], rows.files[spot.file], rows.geometry)
        // The rows of one long line are all of the line you're on.
        let isCurrent =
            !isUnsettled && selection.isEmpty
            && caretSpot.map { codeLines.isSameLine($0, spot) } == true
        let sides = geometry.sides.map { side in
            let own = codeLines.owner(row, on: side) ?? side
            var shown = CodeCell.Side(
                side: side, range: geometry.side(side), text: text(row, own, spot.file),
                changed: changed(row, own, file))
            if let line = row.line(own), !found.isEmpty {
                let place = LinePlace(path: file.path, side: own, line: line)
                shown.found = found[place] ?? []
                shown.foundNow = self.shown?.match.flatMap { $0.at == place ? $0.columns : nil }
            }
            let selected = CodeSelection.selected(spot, on: side, part, codeLines)
            (shown.selected, shown.goesOn) = (selected.range, selected.goesOn)
            shown.isCurrent =
                isCurrent && (!geometry.isSideBySide || selection.caret?.side == side)
            shown.isPicked = row.line(own).map { isPicked($0, own, in: file.path) } ?? false
            for (rows, place) in agentRows where rows.contains(spot) {
                if geometry.isSideBySide, place.side != side { continue }
                shown.hasAgentStripe = true
                // Unified has old lines between the new ones, and those aren't what it's about.
                if row.line(place.side) != nil { shown.isAgents = true }
            }
            return shown
        }
        return CodeCell.Shows(
            row: row, look: geometry.look, sides: sides, isActive: hasKeys,
            isEnd: spot.row + 1 == file.rows.count)
    }

    private func findAgentRows() {
        agentRows = (shown?.agents ?? []).compactMap { place in
            let end = LinePlace(path: place.path, side: place.side, line: place.line)
            var start = end
            start.line = place.startLine ?? place.line
            guard let first = rows.spot(of: start), var last = rows.spot(of: end),
                rows[last].line(place.side) == place.line, first <= last
            else { return nil }
            // A long line has more than one row.
            while let next = rows.after(last), codeLines.isSameLine(last, next) { last = next }
            return (first...last, place)
        }
    }

    private func isPicked(_ line: Int, _ side: DiffSide, in path: String) -> Bool {
        shown?.picked.contains {
            $0.path == path && $0.side == side && $0.line >= line
                && ($0.startLine ?? $0.line) <= line
        } ?? false
    }

    func text(_ row: CodeRow, _ side: DiffSide, _ file: Int) -> DrawnText? {
        guard let line = row.line(side) else { return nil }
        let file = rows.files[file]
        let key = Text(
            place: LinePlace(path: file.path, side: side, line: line), piece: row.number)
        if let made = texts[key] { return made }
        guard let text = file.text(row, side) else { return nil }
        if texts.count >= Self.mostTexts { texts = [:] }
        let made = DrawnText(
            text.text, note: text.note, start: text.start, isPlain: text.isPlain,
            colours: colours(line, side, file), in: rows.geometry.text)
        texts[key] = made
        return made
    }

    // The text never waits for them. Once they're there, its lines are made again.
    private func colours(_ line: Int, _ side: DiffSide, _ file: FileRows) -> [CodeColour] {
        guard let widths = file.widths else { return [] }
        let (path, oldPath) = (file.path, file.shown.oldPath)
        return widths.colours.line(
            line, side, of: widths.diff, path: side == .left ? oldPath ?? path : path
        ) { [weak self] in
            guard let self else { return }
            texts = texts.filter { $0.key.place.path != path || $0.key.place.side != side }
            refresh()
        }
    }

    private func changed(_ row: CodeRow, _ side: DiffSide, _ file: FileRows) -> [Range<Int>] {
        guard row.isChanged, let diff = file.shown.diff, let line = row.line(side),
            let other = diff.partner(line, side)
        else { return [] }
        let place = LinePlace(path: file.path, side: side, line: line)
        if let known = words[place] { return known }
        let (old, new) = side == .left ? (line, other) : (other, line)
        let both = ChangedWords.between(diff.line(old, .left), diff.line(new, .right))
        if words.count >= Self.mostTexts { words = [:] }
        words[place] = side == .left ? both.old : both.new
        return words[place] ?? []
    }
}

struct CodeArea: NSViewRepresentable {
    let shown: DiffShown
    let jump: DiffJump?
    let tell: (DiffEvent) -> Void

    func makeNSView(context: Context) -> CodeView { CodeView() }

    func updateNSView(_ view: CodeView, context: Context) {
        view.show(shown, jump: jump, size: context.environment.codeSize, tell: tell)
    }
}
