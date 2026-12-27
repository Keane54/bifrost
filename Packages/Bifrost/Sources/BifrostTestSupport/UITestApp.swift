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
        _ = looksTheSameOnEveryMac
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

    // The settings of the Mac that change what a window looks like. macOS shows wide scroll bars
    // once it finds a mouse, which some of GitHub's Macs have and others don't, and all of those
    // have Reduce motion on. So here the scroll bars are the thin ones and motion isn't reduced,
    // and a test of the other kind asks for it. Only this process is changed, nothing is saved.
    private static let looksTheSameOnEveryMac: Void = {
        let defaults = UserDefaults.standard
        var settings = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        settings["AppleShowScrollBars"] = "WhenScrolling"
        defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        let workspace = NSWorkspace.self
        guard
            let real = class_getInstanceMethod(
                workspace, #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion)),
            let ours = class_getInstanceMethod(
                workspace, #selector(NSWorkspace.reducesMotionInTests))
        else { preconditionFailure("NSWorkspace has no Reduce motion") }
        method_exchangeImplementations(real, ours)
    }()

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

extension NSWorkspace {
    @objc fileprivate dynamic func reducesMotionInTests() -> Bool { false }
}
