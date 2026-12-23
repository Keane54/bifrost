import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostWindows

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
    private func rows() -> [BifrostWindows.TableRow] {
        ["a", "b"].flatMap { group in
            [row("\(group)", 30, isHeading: true)] + (0..<10).map { row("\(group)\($0)", 40) }
        }
    }

    private func row(_ id: String, _ height: CGFloat, isHeading: Bool = false)
        -> BifrostWindows.TableRow
    {
        BifrostWindows.TableRow(
            id: id, height: height, isHeading: isHeading, shows: id, view: { AnyView(Text(id)) })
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
        #expect(top == 360)
        list.scroll(to: "a2", atTop: false)
        #expect(top == 80)
        // The heading itself goes right to the top.
        list.scroll(to: "b", atTop: true)
        #expect(top == 430)
    }

    @Test func whatStartsFurtherDown() {
        #expect(list.below().first?.id == "a5")
        #expect(list.below(slack: 40).first?.id == "a4")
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
    }
}
