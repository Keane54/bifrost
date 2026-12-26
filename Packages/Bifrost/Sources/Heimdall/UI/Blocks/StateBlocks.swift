import BifrostLook
import SwiftUI

// The blocks that say what state a panel is in: Loading and EmptyState.

// Bifrost's loader icon turning once a second, with the module's label beside it. With Reduce
// Motion on the icon stays still.
@MainActor
struct LoadingBlock: View {
    let node: MirrorNode
    @Environment(\.blockLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Off under a module panel's notice, when nothing is loading any more.
    @Environment(\.isEnabled) private var allowed

    var body: some View {
        let style = look.style
        HStack(spacing: style.points(6)) {
            loader(ButtonIcon(icon: .loader, size: style.points(BlockSize.icon)))
            if let label = node.string("label") {
                Text(verbatim: label).font(style.font(BlockSize.text))
            }
        }
        .foregroundStyle(style.dim)
        .accessibilityElement(children: .combine)
    }

    // A turn ends at 360 degrees, which looks the same as the start, so the repeat has no jump.
    @ViewBuilder
    private func loader(_ icon: ButtonIcon) -> some View {
        if reduceMotion || !allowed {
            icon
        } else {
            icon.keyframeAnimator(initialValue: Angle.zero, repeating: true) { view, angle in
                view.rotationEffect(angle)
            } keyframes: { _ in
                LinearKeyframe(Angle.degrees(360), duration: 1)
            }
        }
    }
}

// What a panel shows when it has nothing to list: an optional icon, the title and an optional
// detail, centred.
@MainActor
struct EmptyStateBlock: View {
    let node: MirrorNode
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        VStack(spacing: style.points(6)) {
            if let icon = node.string("icon").flatMap(BlockIcons.icon) {
                ButtonIcon(icon: icon, size: style.points(BlockSize.emptyIcon))
                    .foregroundStyle(style.dim)
            }
            Text(verbatim: node.string("title") ?? "")
                .font(style.font(BlockSize.emptyTitle, weight: .medium))
                .foregroundStyle(ThemeTokens.textStrong.color)
            if let detail = node.string("detail") {
                Text(verbatim: detail)
                    .font(style.font(BlockSize.text))
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, style.points(16))
        .accessibilityElement(children: .combine)
    }
}
