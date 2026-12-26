import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviewsUI

// The lists of the review window in their plain style (docs/behaviour/review-window.md, "What
// never moves"): the headings that stay, and where the keys and the pointer go.
@Suite("a list with headings", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct RowTableTests {
    private let list = RowTable(hasLines: true)
    private let window: NSWindow

    init() {
        UITestApp.prepare()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list
        list.show(rows())
        window.layoutIfNeeded()
    }

    // A heading of 30 and ten rows of 40, twice.
    private func rows() -> [BifrostReviewsUI.TableRow] {
        ["a", "b"].flatMap { group in
            [row("\(group)", 30, isHeading: true)] + (0..<10).map { row("\(group)\($0)", 40) }
        }
    }

    private func row(
        _ id: String, _ height: CGFloat, isHeading: Bool = false, isSelectable: Bool = true
    ) -> BifrostReviewsUI.TableRow {
        BifrostReviewsUI.TableRow(
            id: id, height: height, isSelectable: isSelectable, isHeading: isHeading, shows: id,
            view: { AnyView(Text(id)) }, menu: { NSMenu(title: id) })
    }

    private var top: CGFloat { list.contentView.bounds.minY }

    // The cell of a row goes from edge to edge, and so does the one of a heading.
    @Test func everyRowIsAsWideAsTheList() throws {
        for index in 0..<3 {
            let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
            #expect(row is LookRow)
            window.layoutIfNeeded()
            let cell = try #require(row.subviews.first { $0 is RowCell })
            #expect(cell.frame.minX == 0 && cell.frame.width == list.contentView.bounds.width)
        }
    }

    @Test func aHeadingNeverCoversTheRowYouGoTo() {
        list.scroll(to: "a9", atTop: true)
        // Right below its heading, which is 30 high and stays.
        expectEqual(top, 360)
        list.scroll(to: "a2", atTop: false)
        expectEqual(top, 80)
        // The heading itself goes right to the top.
        list.scroll(to: "b", atTop: true)
        expectEqual(top, 430)
    }

    // It says which row the pointer is on, once for each.
    @Test func theRowUnderThePointer() throws {
        var rows: [String?] = []
        list.onPointed = { rows.append($0) }
        func move(toRow index: Int, _ past: CGFloat = 5) throws {
            let y = list.table.rect(ofRow: index).minY + past
            let place = list.table.convert(NSPoint(x: 20, y: y), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: place, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 0, pressure: 0))
            list.table.mouseMoved(with: event)
        }
        _ = list.table.rowView(atRow: 1, makeIfNecessary: true)
        _ = list.table.rowView(atRow: 2, makeIfNecessary: true)
        try move(toRow: 1)
        try move(toRow: 1, 20)
        try move(toRow: 2)
        expectEqual(rows, ["a0", "a1"])
    }

    // A right-click gets the menu of what's under the pointer, and a heading that stands over other
    // rows is what's there.
    @Test func aRightClickGetsTheMenuUnderThePointer() throws {
        func menu(atY y: CGFloat) throws -> String? {
            let place = list.contentView.convert(NSPoint(x: 20, y: top + y), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1))
            return list.table.menu(for: event)?.title
        }
        expectEqual(try menu(atY: 5), "a")
        expectEqual(try menu(atY: 35), "a0")
        list.scroll(to: "b2", atTop: true)
        window.layoutIfNeeded()
        expectEqual(try menu(atY: 5), "b")
        expectEqual(try menu(atY: 35), "b2")
    }

    @Test func whatStartsFurtherDown() {
        expectEqual(list.below().first?.id, "a5")
        expectEqual(list.below(slack: 40).first?.id, "a4")
        list.scroll(to: "b9", atTop: false)
        #expect(list.below().isEmpty)
    }

    @Test func aNewTextOfAHeadingIsDrawn() throws {
        var new = rows()
        new[0].shows = "other"
        new[0].view = { AnyView(Text("other")) }
        let row = try #require(list.table.rowView(atRow: 0, makeIfNecessary: true))
        let cell = try #require(row.subviews.first { $0 is RowCell })
        list.show(new)
        #expect(cell.superview === row && list.rows[0].shows == AnyHashable("other"))
    }

    // What you were reading stays where it was, also when the row at the top went somewhere else.
    @Test func aRowThatMovesTakesNothingWithIt() {
        list.select(["a3"])
        list.scroll(to: "a4", atTop: true)
        let before = list.table.rect(ofRow: 6).minY - top
        var new = rows()
        // a3 is the one under the heading then.
        new.append(new.remove(at: 4))
        list.show(new)
        #expect(list.selection == ["a3"] && list.table.selectedRow == new.count - 1)
        #expect(list.rows[5].id == "a5" && list.table.rect(ofRow: 5).minY - top == before)
    }

    // An arrow key passes over a heading, and says so when there's no row to go to.
    @Test func theArrowKeys() throws {
        var stuck: [Int] = []
        list.onStuck = { stuck.append($0) }
        window.makeFirstResponder(list.table)
        func press(_ key: NSEvent.SpecialKey, _ code: UInt16) throws {
            let text = String(key.unicodeScalar)
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            list.table.keyDown(with: event)
        }
        list.select(["a9"])
        try press(.downArrow, 125)
        #expect(list.selection == ["b0"] && stuck.isEmpty)
        list.select(["b9"])
        try press(.downArrow, 125)
        #expect(list.selection == ["b9"] && stuck == [1])
        list.select(["a0"])
        try press(.upArrow, 126)
        #expect(list.selection == ["a0"] && stuck == [1, -1])
        // Over a small heading too, which isn't one that stays.
        var new = rows()
        new.insert(row("small", 20, isSelectable: false), at: 3)
        list.show(new)
        list.select(["a1"])
        try press(.downArrow, 125)
        expectEqual(list.selection, ["a2"])
        try press(.upArrow, 126)
        #expect(list.selection == ["a1"] && stuck == [1, -1])
    }
}
