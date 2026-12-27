import AppKit
import BifrostTestSupport
import BifrostWindows
import Testing

// Mouse events that AppKit itself hands to the views, where MouseDriver picks the view and calls
// it. NSWindow drops the events of a window that was never ordered in, so this one is, but where
// nobody can see it: far off every screen, fully see-through and behind everything. An event goes
// straight to the window in our own process, so the pointer, the focus and the other apps of the
// Mac never notice.
//
// Whether a Mac hands on the events of such a window is up to macOS. So a small window of our own
// tries it first, and where that doesn't work init throws NoRealClicks, which fails the test and
// says that nothing was checked. A sweep must never pass because its clicks went nowhere.
//
// Two things here still aren't AppKit's. An open Bifrost menu watches the presses of the whole app
// with a monitor, and an event through NSApplication would set off the monitors of the menus that
// other tests have open, so the event goes to this menu's own handleMouse first. And the
// window has to be a plain one that can't become the key window. AppKit keeps the first click on
// any other to itself, as that click only brings the window to the front, so it isn't tested.
// Don't send a left press to an NSControl either: it waits for the release in an event loop of its
// own. Nothing is posted (see UITestApp).
@MainActor
package final class RealClicks {
    package let window: NSWindow
    private let menu: BifrostMenu?

    package init(_ window: NSWindow, menu: BifrostMenu? = nil) throws {
        UITestApp.prepare()
        try Self.works.get()
        try #require(!window.canBecomeKey, "AppKit keeps the first click on such a window")
        self.window = window
        self.menu = menu
        Self.hide(window)
        // The panels of the menu open over the window, so they're as far off the screen.
        let place = window.frame
        menu?.visibleFrame = { _ in place }
    }

    package func close() {
        menu?.close()
        window.orderOut(nil)
    }

    // A press and its release at a point of a view, with a drag of no distance between. The press
    // goes to the window somebody would hit there, a panel of the open menu or else the window. The
    // rest goes to that one too, as it does with a real mouse, whatever the press has opened.
    //
    // There's no way to send only a press. While a SwiftUI view waits for a release, SwiftUI takes
    // no click in any window of the process, so the clicks of a test that runs at the same time
    // would do nothing.
    package func click(_ button: Button, at point: CGPoint, in view: NSView) throws {
        let from = try #require(view.window)
        let screen = from.convertPoint(toScreen: view.convert(point, to: nil))
        let panels: [NSWindow] = menu?.panels ?? []
        let target = panels.last { $0.frame.contains(screen) } ?? window
        let place = target.convertPoint(fromScreen: screen)
        if button == .left {
            let hit = target.contentView?.superview?.hitTest(place)
            try #require(!(hit is NSControl), "a left press would wait in \(hit as Any)")
        }
        for type in button.events {
            let event = try Self.event(type, at: place, in: target)
            if let menu, menu.isOpen, menu.handleMouse(event) == nil { continue }
            target.sendEvent(event)
        }
        for shown in [window] + (window.childWindows ?? []) where !Self.isHidden(shown) {
            shown.orderOut(nil)
            Issue.record("A window of the click sweep was on the screen, at \(shown.frame).")
        }
    }

    package enum Button: CaseIterable {
        case left, right, other

        package var events: [NSEvent.EventType] {
            switch self {
            case .left: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            case .right: [.rightMouseDown, .rightMouseDragged, .rightMouseUp]
            case .other: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]
            }
        }
    }

    // MARK: - The hidden window

    private static func hide(_ window: NSWindow) {
        let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
        let bottom = NSScreen.screens.map(\.frame.minY).min() ?? 0
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: left - 20_000, y: bottom - 20_000))
        window.orderBack(nil)
    }

    private static func isHidden(_ window: NSWindow) -> Bool {
        !window.isVisible || !NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }

    private static func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow)
        throws -> NSEvent
    {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1))
        // AppKit makes every one of them with the number of the left button, and SwiftUI goes by
        // the number: a right-click pressed its buttons, which it never does with a real mouse.
        let number: Int64 =
            switch type {
            case .rightMouseDown, .rightMouseDragged, .rightMouseUp: 1
            case .otherMouseDown, .otherMouseDragged, .otherMouseUp: 2
            default: 0
            }
        guard number > 0 else { return event }
        let numbered = try #require(event.cgEvent)
        numbered.setIntegerValueField(.mouseEventButtonNumber, value: number)
        return try #require(NSEvent(cgEvent: numbered))
    }

    // MARK: - Whether this Mac does it

    // Two views, one over the other. AppKit has to give the front one a left click and the focus,
    // its release to the same view though the pointer left it, and a right-click.
    private static let works = Result { try tryOut() }

    private static func tryOut() throws {
        let window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let (behind, front) = (Heard(), Heard())
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        behind.frame = content.bounds
        front.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        content.addSubview(behind)
        content.addSubview(front)
        window.contentView = content
        hide(window)
        defer { window.close() }
        let (inside, outside) = (NSPoint(x: 50, y: 50), NSPoint(x: 150, y: 50))
        let hidden = isHidden(window)
        for (type, point) in [
            (NSEvent.EventType.leftMouseDown, inside), (.leftMouseUp, outside),
            (.rightMouseDown, inside),
        ] where hidden {
            window.sendEvent(try event(type, at: point, in: window))
        }
        guard front.types == [.leftMouseDown, .leftMouseUp, .rightMouseDown],
            behind.types.isEmpty, window.firstResponder === front
        else { throw NoRealClicks(hidden: hidden, front: front.types, behind: behind.types) }
    }

    private final class Heard: NSView {
        var types: [NSEvent.EventType] = []
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { types.append(event.type) }
        override func mouseUp(with event: NSEvent) { types.append(event.type) }
        override func rightMouseDown(with event: NSEvent) { types.append(event.type) }
    }
}

package struct NoRealClicks: Error, CustomStringConvertible {
    package let hidden: Bool
    package let front: [NSEvent.EventType]
    package let behind: [NSEvent.EventType]

    package var description: String {
        let why =
            hidden
            ? "the view in front got \(front.map(\.rawValue)) and the one behind "
                + "\(behind.map(\.rawValue))"
            : "the window wouldn't stay off the screen"
        return """
            NOTHING WAS CHECKED: this Mac (macOS \
            \(ProcessInfo.processInfo.operatingSystemVersionString)) gave a hidden window no real \
            clicks, as \(why). This says nothing about Bifrost.
            """
    }
}
