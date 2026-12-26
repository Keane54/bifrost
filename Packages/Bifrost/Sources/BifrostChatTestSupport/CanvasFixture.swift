import AppKit
import BifrostLayout
import BifrostTestSupport
import BifrostWindows
import Observation

// The helpers panel(_:) and rect(_:_:_:_:) are in BifrostTestSupport (LayoutValues.swift).

// A body that takes each press, as a terminal or a SwiftUI control does: the press does not go
// up the responder chain to the frame. It can be the first responder. It counts each time it
// leaves its window, and the right and other-button presses it gets, so a test can tell when a
// press meant for another frame reached it. It takes the drags, the releases of those buttons,
// the scrolls and the cursor updates too, and keeps their kinds in order.
package final class FakeBody: NSView {
    package private(set) var leftWindow = 0
    package private(set) var rightPresses = 0
    package private(set) var otherPresses = 0
    package private(set) var passedOn: [NSEvent.EventType] = []
    private var leftEvents = 0
    // The number of mouse events so far, of every button and kind.
    package var heard: Int { leftEvents + rightPresses + otherPresses + passedOn.count }

    package override var acceptsFirstResponder: Bool { true }
    package override func mouseDown(with event: NSEvent) { leftEvents += 1 }
    package override func mouseDragged(with event: NSEvent) { leftEvents += 1 }
    package override func mouseUp(with event: NSEvent) { leftEvents += 1 }
    package override func rightMouseDown(with event: NSEvent) { rightPresses += 1 }
    package override func otherMouseDown(with event: NSEvent) { otherPresses += 1 }
    package override func rightMouseDragged(with event: NSEvent) { passedOn.append(event.type) }
    package override func rightMouseUp(with event: NSEvent) { passedOn.append(event.type) }
    package override func otherMouseDragged(with event: NSEvent) { passedOn.append(event.type) }
    package override func otherMouseUp(with event: NSEvent) { passedOn.append(event.type) }
    package override func scrollWheel(with event: NSEvent) { passedOn.append(event.type) }
    package override func cursorUpdate(with event: NSEvent) { passedOn.append(event.type) }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && window != nil { leftWindow += 1 }
    }
}

// The bodies of the canvas tests: a FakeBody for each panel. The test reads how many bodies the
// canvas made and released. The titles are observable, as the titles of the app are.
@MainActor
@Observable
package final class FakeBodies: PanelBodies {
    @ObservationIgnored package private(set) var views: [PanelID: FakeBody] = [:]
    @ObservationIgnored package private(set) var made: [PanelID: Int] = [:]
    @ObservationIgnored package private(set) var released: [PanelID] = []
    // A body of another kind for a panel, such as a chat body, which the canvas gets in place
    // of a FakeBody.
    @ObservationIgnored package var given: [PanelID: NSView] = [:]
    package var titles: [PanelID: String] = [:]

    package init() {}

    package func body(for panel: PanelID) -> NSView {
        if let view = given[panel] { return view }
        if let view = views[panel] { return view }
        let view = FakeBody()
        views[panel] = view
        made[panel, default: 0] += 1
        return view
    }

    package func title(for panel: PanelID) -> String { titles[panel] ?? panel.text }

    package func releaseBody(for panel: PanelID) {
        released.append(panel)
        views[panel] = nil
    }

    // The next body of the panel is a new body, with no release of the old one, as when a part
    // came after the start (PanelBodiesHub.add).
    package func replaceBody(of panel: PanelID) {
        views[panel] = nil
    }
}

// A canvas of 1200 by 800 points in a window that is never ordered front. At the scale 100, one
// layout unit is one point. The fixture gives each change of the model to the canvas, then to
// the UI store when a test sets one, as the shell does.
@MainActor
package final class CanvasFixture {
    package let window: NSWindow
    package let model: WindowLayoutModel
    package let bodies = FakeBodies()
    package let canvas: CanvasView
    package let mouse: MouseDriver
    // The UI store that keeps the layout, or nil.
    package var store: UIStateStore?

    // The visible frame of the screen of the tests, in screen coordinates.
    package static let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)

    // makeWindow makes the window, for a test that needs another kind than a SnapshotWindow.
    package init(
        size: CGSize = CGSize(width: 1200, height: 800),
        settings: CanvasSettings = CanvasSettings(),
        makeWindow: (NSRect) -> NSWindow = {
            SnapshotWindow(
                contentRect: $0, styleMask: [.borderless], backing: .buffered, defer: false)
        }
    ) {
        UITestApp.prepare()
        let rect = NSRect(origin: .zero, size: size)
        window = makeWindow(rect)
        window.isReleasedWhenClosed = false
        model = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
        bodies.titles = [
            panel("settings"): "Settings", panel("watchlist"): "Watchlist",
            panel("event-log"): "Event log", panel("reviews"): "Reviews",
        ]
        canvas = CanvasView(model: model, bodies: bodies, settings: settings)
        // The Panel menu stays inside a screen of the size of the window.
        canvas.bifrostMenu.visibleFrame = { _ in Self.screen }
        mouse = MouseDriver(window: window)
        model.onChange = { [weak self] change in self?.changed(change) }
        canvas.frame = NSRect(origin: .zero, size: size)
        window.contentView = canvas
    }

    private func changed(_ change: WindowLayoutModel.Change) {
        canvas.modelChanged(change)
        if let store { model.save(change, to: store) }
    }

    // Open a panel in a new frame at a rect. The result is the frame.
    @discardableResult
    package func open(_ raw: String, at r: LayoutRect) -> FrameID {
        model.apply(.open(panel(raw)))
        guard let frame = model.layout.frame(of: panel(raw)) else {
            preconditionFailure("no frame for \(raw)")
        }
        model.apply(.setRect(frame.id, r))
        return frame.id
    }

    package func frame(_ id: FrameID) -> LayoutFrame? { model.layout.frames.first { $0.id == id } }

    // The centre of a view in the coordinates of the canvas.
    package func centre(of view: NSView) -> CGPoint {
        let r = canvas.convert(view.bounds, from: view)
        return CGPoint(x: r.midX, y: r.midY)
    }

    package func close() { window.close() }
}
