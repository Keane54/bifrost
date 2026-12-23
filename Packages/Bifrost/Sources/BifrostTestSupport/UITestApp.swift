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
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        if app.appearance?.name != .darkAqua { app.appearance = NSAppearance(named: .darkAqua) }
    }

    // Gives the event to the window as the app's key window. Since macOS 27 AppKit sends an Esc or
    // a Tab that no view took to the app's key window, where it once went to the window that had
    // the event, and a test window is never the real one.
    package static func send(_ event: NSEvent, to window: NSWindow) {
        asKeyWindow(window) { window.sendEvent(event) }
    }

    // Runs the work with the window as the app's key window. An action of the menu with no target
    // goes to that one too.
    package static func asKeyWindow<Value>(_ window: NSWindow, _ work: () -> Value) -> Value {
        prepare()
        _ = answersForTheEvent
        windowOfEvent = window
        defer { windowOfEvent = nil }
        return work()
    }

    fileprivate static weak var windowOfEvent: NSWindow?

    // NSApplication itself gives the window of the event as its key window. An app class of our
    // own can't do that for sure: the first code that touches the app decides its class, and that
    // can be a view that a test makes before prepare().
    private static let answersForTheEvent: Void = {
        let app = NSApplication.self
        guard
            let real = class_getInstanceMethod(app, #selector(getter: NSApplication.keyWindow)),
            let ours = class_getInstanceMethod(app, #selector(NSApplication.keyWindowInTests))
        else { preconditionFailure("NSApplication has no keyWindow") }
        method_exchangeImplementations(real, ours)
    }()
}

extension NSApplication {
    // After the exchange this name leads to AppKit's own keyWindow.
    @objc fileprivate dynamic func keyWindowInTests() -> NSWindow? {
        UITestApp.windowOfEvent ?? keyWindowInTests()
    }
}
