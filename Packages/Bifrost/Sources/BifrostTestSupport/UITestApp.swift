import AppKit

// The app object of the UI tests. The tests make views and windows, but the test process never
// becomes an active app: it shows no Dock icon and takes no key focus. The tests never order a
// window front. The app is dark, as Bifrost is.
@MainActor
package enum UITestApp {
    package static func prepare() {
        // AppKit offers a text field the codes that come in by Mail or Messages, in a panel of its
        // own. The tests run on the plain run loop of Swift's main, which stops at the first event
        // AppKit posts, so a panel that opens can end the whole run part way with exit 0. This
        // default is only for this process, nothing is saved.
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])
        let app = TestApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        if app.appearance?.name != .darkAqua { app.appearance = NSAppearance(named: .darkAqua) }
    }

    // Gives the event to the window as the app's key window. Since macOS 27 AppKit sends an Esc or
    // a Tab that no view took to the app's key window, where it once went to the window that had
    // the event, and a test window is never the real one.
    package static func send(_ event: NSEvent, to window: NSWindow) {
        prepare()
        let app = NSApplication.shared as? TestApplication
        app?.windowOfEvent = window
        defer { app?.windowOfEvent = nil }
        window.sendEvent(event)
    }
}

// The app of the tests, whose key window can be a test's own while it handles an event.
private final class TestApplication: NSApplication {
    weak var windowOfEvent: NSWindow?

    override var keyWindow: NSWindow? { windowOfEvent ?? super.keyWindow }
}
