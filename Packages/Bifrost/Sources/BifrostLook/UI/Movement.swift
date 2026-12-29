// How things move in a list, in tabs and in tiles (docs/behaviour/look.md, "Movement"). What stays
// slides from where it was to its new place, what goes fades out where it was, and what's new
// fades in once there's room for it. With Reduce motion everything is just there.
//
// Each thing keeps its identity, and the change of the model runs inside Movement.run. SwiftUI
// knows where everything was, so it does the rest.
import AppKit
import SwiftUI

package enum Movement {
    // How long a slide takes. A tile is larger than a row of a list, so it takes a bit longer.
    package static let row = 0.26
    package static let tile = 0.34

    // Fast at first and slow at the end, so it's clear at once where something goes.
    package static func ease(_ time: Double) -> Animation {
        .timingCurve(0.2, 0.75, 0.2, 1, duration: time)
    }

    @MainActor package static var isOff: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // Change something and slide to it. slides is false for a change nobody should see move, such
    // as another size of the window.
    @MainActor
    package static func run(_ time: Double, slides: Bool = true, _ change: () -> Void) {
        let slides = slides && !isOff
        var transaction = Transaction(animation: slides ? ease(time) : nil)
        transaction.disablesAnimations = !slides
        withTransaction(transaction, change)
    }
}

extension AnyTransition {
    // Fades in after a wait, when what was there has moved away, and out at once.
    package static func fade(in time: Double = 0.19, after wait: Double = 0) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(Movement.ease(time).delay(wait)),
            removal: .opacity.animation(Movement.ease(0.13)))
    }
}
