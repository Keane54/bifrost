import SwiftUI

// An icon that turns one time each second, linear and with no end, while turning is true. With
// Reduce Motion on, or while turning is false, it does not turn. A turn ends at 360 degrees, which
// looks the same as the start, so the repeat has no jump.
package struct TurningIcon: View {
    // The time of one turn, in seconds.
    package nonisolated static let turn: TimeInterval = 1

    // True when the icon turns: it is asked to, and Reduce Motion is off.
    nonisolated static func turns(_ turning: Bool, reduceMotion: Bool) -> Bool {
        turning && !reduceMotion
    }

    private let turning: Bool
    private let icon: ButtonIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(turning: Bool, icon: ButtonIcon) {
        self.turning = turning
        self.icon = icon
    }

    package var body: some View {
        if Self.turns(turning, reduceMotion: reduceMotion) {
            icon.keyframeAnimator(initialValue: Angle.zero, repeating: true) { view, angle in
                view.rotationEffect(angle)
            } keyframes: { _ in
                LinearKeyframe(Angle.degrees(360), duration: Self.turn)
            }
        } else {
            icon
        }
    }
}
