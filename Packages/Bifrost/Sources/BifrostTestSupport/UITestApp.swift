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
}
