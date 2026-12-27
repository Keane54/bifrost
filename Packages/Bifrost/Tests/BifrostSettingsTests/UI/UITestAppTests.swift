import AppKit
import BifrostTestSupport
import Foundation
import Testing

// The app object of the UI tests (UITestApp).
@MainActor
@Suite("the app object of the UI tests", .testTimeLimit, .tags(.window))
struct UITestAppTests {
    // The panel comes from macOS a moment after a field starts to edit, and only shows itself when
    // a code has just come in, so this checks the setting that holds it back.
    @Test func noTextFieldOffersACodeFromMailOrMessages() {
        UITestApp.prepare()
        let offers = UserDefaults.standard.object(forKey: "NSAutoFillHeuristicsEnabled") as? Bool
        expectEqual(offers, false)
    }

    @Test func theMacsOwnSettingsChangeNoPicture() {
        UITestApp.prepare()
        expectEqual(NSScroller.preferredScrollerStyle, .overlay)
        #expect(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}
