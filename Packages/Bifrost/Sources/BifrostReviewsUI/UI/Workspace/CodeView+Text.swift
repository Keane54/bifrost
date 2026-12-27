// The caret, the keys, the pointer, copying and find's marks in the code of a review
// (docs/behaviour/review-code.md). CodeSelection knows where the caret goes. This says when, keeps
// it in sight, and shows it.
import AppKit
import BifrostReviews
import SwiftUI

// A selection that's being made with the pointer.
struct Drag {
    enum Unit { case character, word, line }

    let unit: Unit
    let side: DiffSide
    // What was pressed first. All of it stays selected, whichever way it goes.
    let from: CodePlace
    let to: CodePlace
    // It began on a line number.
    let isOfNumbers: Bool
    // In the window, as the code can move under a pointer that doesn't.
    var pointer: NSPoint
    var timer: Timer?
}

// A file the caret goes to once its lines are there.
struct Arrival {
    let path: String
    // -1: its last line, as you came from below.
    var way = 1
    var extends = false
    // An arrow key led there, and then the view goes along.
    var byKey = false
}

extension CodeView {
    var codeLines: CodeLines {
        CodeLines(rows: rows) { spot, side in self.text(self.rows[spot], side, spot.file) }
    }

    // What's typed goes to the code.
    var hasKeys: Bool { code.isFocused && window?.isKeyWindow == true }

    // MARK: - Where the caret is

    // The rows and the marks are worked out once for all the lines that are drawn.
    func findMarks() {
        part = selection.part(codeLines)
        caretSpot = selection.caret.flatMap { codeLines.spot(of: $0) }
    }

    private var caretRect: NSRect? {
        selection.caret.flatMap { codeLines.rect($0, isLate: selection.isLate) }
    }

    var isCaretInSight: Bool {
        guard let rect = caretRect else { return false }
        return Double(rect.minY) >= clear.lowerBound - 0.01
            && Double(rect.maxY) <= clear.upperBound + 0.01
    }

    var isSelectionInSight: Bool {
        guard let part, !part.isEmpty else { return false }
        return rows.top(part.first) < clear.upperBound - 1
            && rows.bottom(part.last) > clear.lowerBound + 1
    }

    // Another comparison may have another line where the caret is.
    func doubtCaret(_ new: DiffShown) {
        guard let shown, new.comparison != shown.comparison else { return }
        if !isUnsettled { lineBefore = selection.caret.map { codeLines.text($0) } }
        endDrag()
        selection.collapse()
        isUnsettled = true
        arriving = nil
    }

    // There are lines to see. The caret stays when it's still on what it was on, and otherwise it's
    // on the first line you can see of the file you're reading, so the keys work without a click.
    func settleCaret(_ heights: [String: Double]) {
        guard arriving == nil else { return }
        let before = lineBefore
        lineBefore = nil
        if let caret = selection.caret, codeLines.spot(of: caret) != nil,
            before == nil || codeLines.text(caret) == before, isCaretInSight
        {
            isUnsettled = false
        } else {
            let place = firstLine(heights)
            selection.put(place.map { CodeSelection.Mark($0) })
            isUnsettled = place == nil
        }
        refresh()
        sayMoved()
    }

    // The first whole line of the file that takes up the most of the view.
    private func firstLine(_ heights: [String: Double]) -> CodePlace? {
        let order = heights.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        let lines = codeLines
        for path in order.map(\.key) {
            for spot in rows.spots(clear) where rows.files[spot.file].path == path {
                guard rows.top(spot) >= clear.lowerBound - 0.01 else { continue }
                for side in rows.geometry.sides.reversed() {
                    if let place = lines.place(spot, on: side) { return place }
                }
            }
        }
        return nil
    }

    func sayMoved() {
        if let event = movedEvent { later(event) }
    }

    private func sayMovedNow() {
        if let event = movedEvent { say(event) }
    }

    private var movedEvent: DiffEvent? {
        guard let caret = selection.caret, codeLines.spot(of: caret) != nil else { return nil }
        return .moved(caret: codeLines.linePlace(caret), selection: selection.places(codeLines))
    }

    // MARK: - Going somewhere

    // The window went to a file. Its lines may not be there yet.
    func putCaret(atStartOf path: String) {
        endDrag()
        arriving = Arrival(path: path)
        arrive()
    }

    func arrive() {
        guard let arrival = arriving, let file = rows.file(arrival.path) else { return }
        let shown = rows.files[file].shown
        guard shown.folded || shown.diff != nil else { return }
        arriving = nil
        let side = selection.caret?.side ?? .right
        let sides = rows.geometry.isSideBySide && side == .left ? [side, .right] : [.right, .left]
        for side in sides {
            guard let spot = codeLines.end(-arrival.way, on: side, in: file),
                let start = codeLines.place(spot, on: side)
            else { continue }
            let place = arrival.way > 0 ? start : codeLines.end(of: start)
            if arrival.extends, let mark = selection.mark {
                selection.put(CodeSelection.Mark(mark.fixed, place))
            } else {
                selection.put(CodeSelection.Mark(place))
            }
            isUnsettled = false
            if arrival.byKey { keepInSight(arrival.way) }
            refresh()
            sayMoved()
            return
        }
        // It has no lines to be on, so the caret waits at its header for the next key. The window
        // has to know, or once the file's open it'd take the line you came from for the caret's.
        let place = CodePlace(path: arrival.path, side: .right, line: 1)
        selection.put(CodeSelection.Mark(place))
        isUnsettled = false
        refresh()
        later(.moved(caret: place.linePlace, selection: []))
    }

    // The window went to a line, to several of them, or to what find has found.
    func putCaret(on place: FindingPlace) {
        endDrag()
        arriving = nil
        isUnsettled = false
        var to = CodePlace(path: place.path, side: place.side, line: place.line)
        // The lines of a finding or a comment are marked already, so those keep their own colours.
        let isMarked =
            shown.map { $0.agents.contains(place) || $0.comments.contains(place) } == true
        if let start = place.startLine, start != place.line, !isMarked {
            let from = CodePlace(path: place.path, side: place.side, line: start)
            to = codeLines.end(of: to)
            selection.put(CodeSelection.Mark(from, to, side: place.side))
        } else {
            if let match = shown?.match, match.at == to.linePlace {
                to.at = match.columns.lowerBound
            }
            selection.put(CodeSelection.Mark(to))
        }
        // Side by side it's in the side you're on, and unified it goes by the line's own.
        selection.settle(codeLines)
        // The line may not be there any more, or be in a gap that's closed. The keys would go on
        // from the line you came from, so the caret is on the next one there is.
        if let caret = selection.caret, codeLines.spot(of: caret) == nil {
            _ = selection.move(.row, 1, extends: false, in: codeLines)
        }
        refresh()
    }

    // MARK: - The keys

    func move(_ step: CodeSelection.Step, _ way: Int, extends: Bool = false) {
        guard drag == nil, arriving == nil, !rows.files.isEmpty else { return }
        if selection.caret == nil, let file = rows.file(at: clear.lowerBound) {
            let path = rows.files[file].path
            selection.put(CodeSelection.Mark(CodePlace(path: path, side: .right, line: 1)))
        }
        let before = selection
        // Nobody can guess the lines of a file that isn't there, so the caret waits for them.
        let next = before.caret.flatMap { codeLines.loading(from: $0, way) }
        let look = rows.geometry.look
        let page = max(look.row, clear.upperBound - clear.lowerBound - 2 * look.row)
        let hasMoved = selection.move(step, way, extends: extends, in: codeLines, page: page)
        isUnsettled = false
        if step == .all {
            goToEnd(way, extends)
        } else if !hasMoved, let next, step != .rowEnd, step != .line {
            selection = before
            wait(for: next, way, extends)
        } else {
            keepInSight(way)
        }
        refresh()
        sayMoved()
    }

    // Shows the "Loading" of a file, which has it loaded, and the caret goes there after that.
    private func wait(for spot: CodeRows.Spot, _ way: Int, _ extends: Bool) {
        arriving = Arrival(
            path: rows.files[spot.file].path, way: way, extends: extends, byKey: true)
        let screen = clear.upperBound - clear.lowerBound
        go(to: way > 0 ? rows.top(spot) - rows.geometry.look.header : rows.bottom(spot) - screen)
    }

    // The very top or the very end of it all, and not only where the caret can be.
    private func goToEnd(_ way: Int, _ extends: Bool) {
        let file = way < 0 ? 0 : rows.files.count - 1
        if rows.files[file].rows.contains(where: { $0.kind == .loading }) {
            arriving = Arrival(
                path: rows.files[file].path, way: -way, extends: extends, byKey: true)
        }
        go(to: way < 0 ? 0 : rows.height)
    }

    // Option+Cmd with Left or Right: the other side, on the same row.
    func cross(to side: DiffSide) {
        guard rows.geometry.isSideBySide, drag == nil, let caret = selection.caret,
            caret.side != side, let rect = caretRect
        else { return }
        let lines = codeLines
        let x = lines.textX(Double(rect.minX), caret.side) + Double(rows.geometry.look.gutter)
        let point = NSPoint(x: rows.geometry.side(side).lowerBound + x, y: rect.midY)
        guard let place = lines.place(near: point, on: side) else { return }
        selection.put(CodeSelection.Mark(place))
        keepInSight(0)
        refresh()
        sayMoved()
    }

    // Scrolls so that there are a few rows more to read where the caret's going, and never lets it
    // under the header or the bar. From far away it lands a third down, with code all round it.
    func keepInSight(_ way: Int) {
        guard let rect = caretRect else { return }
        let look = rows.geometry.look
        let (caretTop, caretEnd) = (Double(rect.minY), Double(rect.maxY))
        let height = bottom - top
        let ahead = min(look.ahead * look.row, max(0, (height - look.header - look.row) / 3))
        let above = look.header + (way < 0 ? ahead : 0)
        let below = way > 0 ? ahead : 0
        if caretTop >= top + above - 0.01, caretEnd <= bottom - below + 0.01 { return }
        let isFar = caretEnd < top - height / 2 || caretTop > bottom + height / 2
        if isFar {
            go(to: caretTop - (height / 3).rounded())
        } else if caretTop < top + above {
            go(to: caretTop - above)
        } else {
            go(to: caretEnd + below - height)
        }
    }

    // A page or an end, as these keys do in any text of macOS: the caret stays where it is.
    func scroll(pages: Double) {
        let page = clear.upperBound - clear.lowerBound - 2 * rows.geometry.look.row
        let to = pages.isFinite ? top + pages * page : pages < 0 ? 0 : rows.height
        contentView.scroll(
            to: contentView.constrainBoundsRect(
                NSRect(origin: NSPoint(x: 0, y: to), size: contentView.bounds.size)
            ).origin)
        reflectScrolledClipView(contentView)
    }

    // MARK: - Selecting and copying

    // All of the file you're in, as far as it shows. The other files may not even be loaded.
    func selectAll() {
        let caretFile = isCaretInSight ? caretSpot?.file : nil
        let file = caretFile ?? rows.spot(at: clear.lowerBound)?.file
        guard let file, drag == nil else { return }
        let own = selection.caret?.side ?? .right
        let sides =
            rows.geometry.isSideBySide ? [own, own == .left ? .right : .left] : [.right, .left]
        let lines = codeLines
        for side in sides {
            guard let first = lines.end(-1, on: side, only: side, in: file),
                let last = lines.end(1, on: side, only: side, in: file),
                let from = lines.place(first, on: side), let to = lines.place(last, on: side)
            else { continue }
            selection.put(CodeSelection.Mark(from, lines.end(of: to), side: side))
            break
        }
        arriving = nil
        refresh()
        sayMoved()
    }

    var selectedText: String? { selection.text(codeLines) }

    // MARK: - The pointer

    // The line under a point, or nil on a header, a gap, a comment or below everything.
    private func line(at point: NSPoint) -> CodeRows.Spot? {
        guard let spot = rows.spot(at: Double(point.y)), rows[spot].kind == .line,
            Double(point.y) >= 0, Double(point.y) < rows.bottom(spot)
        else { return nil }
        return spot
    }

    private func isOnNumbers(_ point: NSPoint, _ side: DiffSide) -> Bool {
        codeLines.textX(Double(point.x), side) < 0
    }

    func press(_ event: NSEvent) {
        closeMenu()
        let point = code.convert(event.locationInWindow, from: nil)
        guard let spot = line(at: point) else { return }
        endDrag()
        arriving = nil
        let lines = codeLines
        let side = lines.side(at: Double(point.x))
        let isOnNumbers = isOnNumbers(point, side)
        // Beside a line that's only on the other side there's nothing to comment on.
        if isOnNumbers, lines.owner(rows[spot], on: side) == nil { return }
        guard let place = lines.place(near: point, on: side) else { return }
        let unit: Drag.Unit =
            isOnNumbers || event.clickCount > 2 ? .line : event.clickCount == 2 ? .word : .character
        var (from, to) = span(place, unit)
        if event.modifierFlags.contains(.shift), let mark = selection.mark,
            mark.fixed.side == side || !rows.geometry.isSideBySide,
            lines.spot(of: mark.fixed) != nil
        {
            (from, to) = isOnNumbers ? span(mark.fixed, .line) : (mark.fixed, mark.fixed)
        } else {
            selection.put(CodeSelection.Mark(from, to))
        }
        isUnsettled = false
        var drag = Drag(
            unit: unit, side: side, from: from, to: to, isOfNumbers: isOnNumbers,
            pointer: event.locationInWindow)
        // Holding still beyond an edge goes on scrolling, and no event says so.
        let timer = Timer(
            timeInterval: 1 / 60, target: self, selector: #selector(dragOn), userInfo: nil,
            repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        drag.timer = timer
        self.drag = drag
        select(to: point)
    }

    func dragged(_ event: NSEvent) {
        guard drag != nil else { return }
        drag?.pointer = event.locationInWindow
        select(to: code.convert(event.locationInWindow, from: nil))
    }

    // The further out the pointer is, the faster it goes.
    @objc func dragOn() {
        guard let drag else { return }
        let y = Double(code.convert(drag.pointer, from: nil).y)
        let beyond = min(0, y - clear.lowerBound) + max(0, y - clear.upperBound)
        guard beyond != 0 else { return }
        go(to: top + max(-60, min(60, beyond / 3)))
        select(to: code.convert(drag.pointer, from: nil))
    }

    private func select(to point: NSPoint) {
        guard let drag else { return }
        let y = max(clear.lowerBound, min(Double(point.y), clear.upperBound - 1))
        let lines = codeLines
        guard let place = lines.place(near: NSPoint(x: point.x, y: y), on: drag.side) else {
            return
        }
        let (start, end) = span(place, drag.unit)
        selection.put(
            lines.isBefore(start, drag.from)
                ? CodeSelection.Mark(drag.to, start)
                : CodeSelection.Mark(drag.from, lines.isBefore(end, drag.to) ? drag.to : end))
        refresh()
    }

    // The word or the line round a place, or only the place.
    private func span(_ place: CodePlace, _ unit: Drag.Unit) -> (CodePlace, CodePlace) {
        var (from, to) = (place, place)
        switch unit {
        case .character: break
        case .line: (from.at, to) = (0, codeLines.end(of: place))
        case .word:
            let text = codeLines.text(place)
            guard !text.isEmpty else { break }
            let word = NSAttributedString(string: text).doubleClick(
                at: min(place.at, text.utf16.count - 1))
            (from.at, to.at) = (word.location, NSMaxRange(word))
        }
        return (from, to)
    }

    func release() {
        guard let drag else { return }
        endDrag()
        refresh()
        sayMoved()
        if drag.isOfNumbers {
            if let place = selection.lastPlace(codeLines) { later(.pressed(place)) }
        } else {
            openMenu()
        }
    }

    func endDrag() {
        drag?.timer?.invalidate()
        drag = nil
    }

    // The right button is about what's selected, or else about the word under it. False when it's
    // about neither.
    func pick(_ event: NSEvent) -> Bool {
        let point = code.convert(event.locationInWindow, from: nil)
        guard let spot = line(at: point), drag == nil else { return false }
        let lines = codeLines
        let side = lines.side(at: Double(point.x))
        guard !isOnNumbers(point, side), let place = lines.place(near: point, on: side) else {
            return false
        }
        let selected = CodeSelection.selected(spot, on: side, part, lines).range
        if selected?.contains(place.at) == true { return true }
        let (from, to) = span(place, .word)
        selection.put(CodeSelection.Mark(from, to))
        arriving = nil
        refresh()
        sayMoved()
        return true
    }

    // The + stands beside the line under the pointer, and the pointer says what a click would do.
    func hover(_ pointer: NSPoint?) {
        let point = pointer.map { code.convert($0, from: nil) }
        guard let point, drag == nil, let spot = line(at: point), clear.contains(Double(point.y))
        else {
            plus.isHidden = true
            if pointer != nil { NSCursor.arrow.set() }
            return
        }
        let side = codeLines.side(at: Double(point.x))
        (isOnNumbers(point, side) ? NSCursor.arrow : NSCursor.iBeam).set()
        guard shown?.takesComments == true, codeLines.owner(rows[spot], on: side) != nil,
            rows[spot].number == 0
        else {
            plus.isHidden = true
            return
        }
        let look = rows.geometry.look
        plus.frame = NSRect(
            x: rows.geometry.side(side).lowerBound + look.column - 5, y: rows.top(spot) + 1,
            width: look.row - 2, height: look.row - 2)
        plus.look = look
        plus.isHidden = false
    }

    // MARK: - What's over the code

    func placeCaret() {
        let rect = hasKeys && selection.isEmpty && !isUnsettled ? caretRect : nil
        caretView.isHidden = rect == nil
        guard let rect else { return }
        let width = rows.geometry.look.caret
        let frame = NSRect(
            x: rect.minX - width / 2, y: rect.minY + 1, width: width, height: rect.height - 2)
        if caretView.frame != frame { caretView.frame = frame }
        caretView.displayMode = .automatic
    }

    // MARK: - The menus of the selection

    // Once the page knows what's selected, as only then it can say whether a box stands there.
    private func openMenu() {
        guard let mark = selection.mark, !selection.isEmpty else { return }
        Task { [weak self] in
            guard let self, selection.mark == mark, drag == nil, !actions.all.isEmpty,
                !actions.isCoveredNow()
            else { return }
            menuFor = mark
            placeMenu()
        }
    }

    // False when there was none to close.
    @discardableResult
    func closeMenu() -> Bool {
        let wasOpen = !selectionMenu.isHidden
        menuFor = nil
        placeMenu()
        return wasOpen
    }

    var copyAction: CodeAction { .copy { [weak self] in self?.code.copy(nil) } }

    // The page hears where the caret is a moment after it's moved, so it's told once more: what
    // you've chosen is about what you see selected.
    func choose(_ action: CodeAction) {
        closeMenu()
        sayMovedNow()
        action.run()
    }

    func menu(_ event: NSEvent) -> NSMenu {
        closeMenu()
        let menu = NSMenu()
        menu.autoenablesItems = false
        if pick(event), !actions.all.isEmpty {
            for action in actions.all {
                menu.addItem(.action(action) { [weak self] in self?.choose(action) })
            }
            menu.addItem(.separator())
        }
        let copy = copyAction
        menu.addItem(.action(copy, isOn: !selection.isEmpty, copy.run))
        return menu
    }

    // It's about what's selected, so it's by its end and gone when that can't be seen.
    func placeMenu() {
        if selection.mark != menuFor { menuFor = nil }
        guard menuFor != nil, drag == nil, isSelectionInSight, let part else {
            selectionMenu.isHidden = true
            return
        }
        let look = rows.geometry.look
        let side = rows.geometry.side(part.side)
        let size = menuSize
        var y = rows.bottom(part.last) + look.menuGap
        if y + Double(size.height) > bottom {
            let above = rows.top(part.first) - look.menuGap - Double(size.height)
            y = above >= clear.lowerBound ? above : bottom - look.menuGap - Double(size.height)
        }
        selectionMenu.frame = NSRect(
            x: side.lowerBound + look.gutter, y: y,
            width: min(size.width, side.upperBound - side.lowerBound - look.gutter),
            height: size.height)
        selectionMenu.isHidden = false
    }
}

// The + beside the line under the pointer. A click on it is one on the line's number.
final class PlusMark: NSView {
    var look: CodeLook? { didSet { if look?.size != oldValue?.size { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirty: NSRect) {
        guard let look else { return }
        CodeLook.plusBackground.setFill()
        bounds.fill()
        let text = NSAttributedString(
            string: "+", attributes: [.font: look.font, .foregroundColor: CodeLook.plus])
        let size = text.size()
        text.draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

// What's scrolled. It takes the keys that move the caret, and gives every other one to the window.
final class CodeDocument: NSView, NSUserInterfaceValidations {
    weak var owner: CodeView?
    // A test copies to one of its own.
    var pasteboard = NSPasteboard.general
    private(set) var isFocused = false { didSet { if isFocused != oldValue { owner?.refresh() } } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        isFocused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isFocused = false
        return true
    }

    // macOS asks for more than can be seen, so a scroll has something to show before this app gets
    // its turn. A screen each way is enough.
    override func prepareContent(in rect: NSRect) {
        let near = visibleRect.insetBy(dx: 0, dy: -visibleRect.height)
        let part = rect.intersection(near)
        super.prepareContent(in: part.isEmpty ? visibleRect : part)
        owner?.prepared()
    }

    override func layout() {
        super.layout()
        owner?.fitCards()
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if new == nil { owner?.endDrag() }
    }

    // MARK: The pointer

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        owner?.press(event)
    }

    override func mouseDragged(with event: NSEvent) { owner?.dragged(event) }
    override func mouseUp(with event: NSEvent) { owner?.release() }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        return owner?.menu(event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [
                    .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect,
                ], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { owner?.hover(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { owner?.hover(nil) }

    // MARK: Copying

    @objc func copy(_ sender: Any?) {
        // With nothing selected, what's on the pasteboard stays there.
        guard let text = owner?.selectedText else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func selectAll(_ sender: Any?) { owner?.selectAll() }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? owner?.selection.isEmpty == false : true
    }

    // MARK: The keys

    private static let keys: Set<NSEvent.SpecialKey> = [
        .upArrow, .downArrow, .leftArrow, .rightArrow, .home, .end, .pageUp, .pageDown,
    ]

    // macOS says what each of these keys means, with every modifier and as somebody may have set it
    // up. The letters are the ones that move the caret with Control.
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == [.command, .option], let key = event.specialKey,
            key == .leftArrow || key == .rightArrow
        {
            owner?.cross(to: key == .leftArrow ? .left : .right)
        } else if event.specialKey.map(Self.keys.contains) == true
            || flags.contains(.control)
                && "abefnp".contains(event.charactersIgnoringModifiers?.lowercased() ?? "-")
        {
            interpretKeyEvents([event])
        } else {
            super.keyDown(with: event)
        }
    }

    override func moveLeft(_ sender: Any?) { owner?.move(.character, -1) }
    override func moveRight(_ sender: Any?) { owner?.move(.character, 1) }
    override func moveBackward(_ sender: Any?) { owner?.move(.character, -1) }
    override func moveForward(_ sender: Any?) { owner?.move(.character, 1) }
    override func moveUp(_ sender: Any?) { owner?.move(.row, -1) }
    override func moveDown(_ sender: Any?) { owner?.move(.row, 1) }
    override func moveWordLeft(_ sender: Any?) { owner?.move(.word, -1) }
    override func moveWordRight(_ sender: Any?) { owner?.move(.word, 1) }
    override func moveWordBackward(_ sender: Any?) { owner?.move(.word, -1) }
    override func moveWordForward(_ sender: Any?) { owner?.move(.word, 1) }
    override func moveToLeftEndOfLine(_ sender: Any?) { owner?.move(.rowEnd, -1) }
    override func moveToRightEndOfLine(_ sender: Any?) { owner?.move(.rowEnd, 1) }
    override func moveToBeginningOfLine(_ sender: Any?) { owner?.move(.rowEnd, -1) }
    override func moveToEndOfLine(_ sender: Any?) { owner?.move(.rowEnd, 1) }
    override func moveToBeginningOfParagraph(_ sender: Any?) { owner?.move(.line, -1) }
    override func moveToEndOfParagraph(_ sender: Any?) { owner?.move(.line, 1) }
    override func moveToBeginningOfDocument(_ sender: Any?) { owner?.move(.all, -1) }
    override func moveToEndOfDocument(_ sender: Any?) { owner?.move(.all, 1) }
    override func pageUp(_ sender: Any?) { owner?.move(.page, -1) }
    override func pageDown(_ sender: Any?) { owner?.move(.page, 1) }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        owner?.move(.character, -1, extends: true)
    }
    override func moveRightAndModifySelection(_ sender: Any?) {
        owner?.move(.character, 1, extends: true)
    }
    override func moveBackwardAndModifySelection(_ sender: Any?) {
        owner?.move(.character, -1, extends: true)
    }
    override func moveForwardAndModifySelection(_ sender: Any?) {
        owner?.move(.character, 1, extends: true)
    }
    override func moveUpAndModifySelection(_ sender: Any?) { owner?.move(.row, -1, extends: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { owner?.move(.row, 1, extends: true) }
    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        owner?.move(.word, -1, extends: true)
    }
    override func moveWordRightAndModifySelection(_ sender: Any?) {
        owner?.move(.word, 1, extends: true)
    }
    override func moveWordBackwardAndModifySelection(_ sender: Any?) {
        owner?.move(.word, -1, extends: true)
    }
    override func moveWordForwardAndModifySelection(_ sender: Any?) {
        owner?.move(.word, 1, extends: true)
    }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        owner?.move(.rowEnd, -1, extends: true)
    }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        owner?.move(.rowEnd, 1, extends: true)
    }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) {
        owner?.move(.rowEnd, -1, extends: true)
    }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        owner?.move(.rowEnd, 1, extends: true)
    }
    override func moveToBeginningOfParagraphAndModifySelection(_ sender: Any?) {
        owner?.move(.line, -1, extends: true)
    }
    override func moveToEndOfParagraphAndModifySelection(_ sender: Any?) {
        owner?.move(.line, 1, extends: true)
    }
    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) {
        owner?.move(.line, -1, extends: true)
    }
    override func moveParagraphForwardAndModifySelection(_ sender: Any?) {
        owner?.move(.line, 1, extends: true)
    }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        owner?.move(.all, -1, extends: true)
    }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        owner?.move(.all, 1, extends: true)
    }
    override func pageUpAndModifySelection(_ sender: Any?) { owner?.move(.page, -1, extends: true) }
    override func pageDownAndModifySelection(_ sender: Any?) {
        owner?.move(.page, 1, extends: true)
    }

    override func scrollPageUp(_ sender: Any?) { owner?.scroll(pages: -1) }
    override func scrollPageDown(_ sender: Any?) { owner?.scroll(pages: 1) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { owner?.scroll(pages: -.infinity) }
    override func scrollToEndOfDocument(_ sender: Any?) { owner?.scroll(pages: .infinity) }
}
