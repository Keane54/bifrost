import AppKit

// A press on a control that follows the mouse itself. From the press to the release AppKit asks the
// app for each next event, so a test hands it the moves and the release here. Posting them doesn't
// work: a posted event stops the plain run loop of the tests, and the run then ends part way with
// exit 0 (see UITestApp).
@MainActor
enum TrackedPress {
    fileprivate static var events: [NSEvent]?

    // Gives the press to the view, then the rest as AppKit asks for it. The last one has to be the
    // release, or the press never ends. The result is how many AppKit didn't ask for.
    static func send(_ press: NSEvent, then rest: [NSEvent], to view: NSView) -> Int {
        _ = answers
        events = rest
        defer { events = nil }
        view.mouseDown(with: press)
        return events?.count ?? 0
    }

    private static let answers: Void = {
        let app = NSApplication.self
        guard
            let real = class_getInstanceMethod(
                app, #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))),
            let ours = class_getInstanceMethod(
                app, #selector(NSApplication.nextTracked(matching:until:inMode:dequeue:)))
        else { preconditionFailure("NSApplication has no nextEvent") }
        method_exchangeImplementations(real, ours)
    }()
}

extension NSApplication {
    // The two methods swap, so outside a press of a test this name is the real one.
    @objc fileprivate func nextTracked(
        matching mask: NSEvent.EventTypeMask, until limit: Date?, inMode mode: RunLoop.Mode,
        dequeue: Bool
    ) -> NSEvent? {
        guard let events = TrackedPress.events else {
            return nextTracked(matching: mask, until: limit, inMode: mode, dequeue: dequeue)
        }
        let next = events.firstIndex { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }
        guard let next else { return nil }
        if dequeue { TrackedPress.events?.remove(at: next) }
        return events[next]
    }
}
