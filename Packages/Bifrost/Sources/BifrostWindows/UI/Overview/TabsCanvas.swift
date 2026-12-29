// The drawing of the folder tabs (docs/behaviour/overview.md, "Folder tabs"), along the top or the
// right edge. It only draws what the scene says: OverviewListView has the pointer and the
// keyboard, and in Settings there's neither.
import AppKit
import BifrostLayout
import BifrostLook
import SwiftUI

package struct TabsCanvas: View {
    let scene: TabsScene
    // What a screen reader's press does, and its menu.
    var press: (OverviewTarget) -> Void = { _ in }
    var menu: (OverviewSpot) -> Void = { _ in }

    package var body: some View {
        let style = PanelStyle(metrics: scene.metrics, transparency: 0, isSoft: true)
        let isTop = scene.look.position == .top
        ZStack(alignment: .topLeading) {
            if isTop {
                Look.controlEdge.color.frame(height: style.points(1))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .place(scene.strip, style)
            }
            ForEach(scene.faces) { face in
                let selected = scene.selected.flatMap(scene.tab(of:)) == face.id
                FolderTab(
                    face: face, look: scene.look, isPointed: scene.pointed == face.id,
                    isPressed: scene.pressed == face.id, isOpen: scene.open == face.id,
                    outline: selected
                        ? (scene.hasKeyboard ? SoftLook.strong : SoftLook.faint) : nil,
                    style: style
                )
                .equatable()
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityAction { press(face.id) }
                .accessibilityAction(.showMenu) {
                    if case .spot(let spot) = face.id { menu(spot) }
                }
                .place(rect(face, isTop: isTop), style)
                .transition(.fade(in: 0.17, after: 0.11))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SoftLook.field.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Overview")
    }

    // The open one along the top reaches over the line under the tabs, to its card.
    private func rect(_ face: TabsScene.Face, isTop: Bool) -> LayoutRect {
        var rect = face.rect
        if isTop, scene.open == face.id { rect.h += 1 }
        return rect
    }
}

private struct FolderTab: View, @MainActor Equatable {
    let face: TabsScene.Face
    let look: OverviewLook
    let isPointed: Bool
    let isPressed: Bool
    let isOpen: Bool
    // Round the one with the selected session.
    let outline: TokenColour?
    let style: PanelStyle

    static func == (one: Self, two: Self) -> Bool {
        one.face == two.face && one.look == two.look && one.isPointed == two.isPointed
            && one.isPressed == two.isPressed && one.isOpen == two.isOpen
            && one.outline == two.outline && one.style.metrics == two.style.metrics
    }

    private var isTop: Bool { look.position == .top }
    private var isUrgent: Bool { face.edge == .attention || face.edge == .error }
    private var isBright: Bool { isUrgent || isPointed || isOpen }
    // Signs with their number under them, for want of width.
    private var isColumn: Bool { !isTop && !face.hasName && face.count != nil && face.sign != nil }

    var body: some View {
        content
            .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
            .foregroundStyle((isBright ? SoftLook.strong : SoftLook.second).color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isTop ? .center : .leading)
            .background(fill)
            .overlay { if face.isNew { Arrival(colour: colour.color) } }
            .overlay(alignment: isTop ? .top : .leading) {
                colour.color.frame(
                    width: isTop ? nil : style.points(3), height: isTop ? style.points(2) : nil)
            }
            .overlay { edge }
            .clipped()
            .background(TipAnchor(text: face.hasName ? "" : face.name, side: isTop ? .top : .right))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
    }

    private var spoken: String {
        [face.name, face.count.map { "(\($0))" }].compactMap(\.self).joined(separator: " ")
    }

    // MARK: - What it says

    @ViewBuilder private var content: some View {
        if isColumn {
            VStack(spacing: style.points(1)) {
                sign
                count.font(style.font(.second)).frame(height: style.points(14))
            }
            .padding(.leading, style.points(3))
            .frame(maxWidth: .infinity)
        } else if case .more = face.id {
            HStack(spacing: style.points(8)) {
                count
                if face.hasName { name }
            }
            .padding(.leading, style.points(isTop ? 0 : face.hasName ? 14 : 8))
        } else {
            HStack(spacing: style.points(face.hasName ? 8 : 5)) {
                sign
                if face.hasName { name }
                if face.hasName, !isTop, face.count != nil { Spacer(minLength: 0) }
                count.font(style.font(face.hasName ? .name : .second))
            }
            .padding(.leading, style.points(face.hasName ? (isTop ? 12 : 14) : isTop ? 9 : 11))
            .padding(.trailing, style.points(isTop && face.hasName ? 13 : 10))
        }
    }

    @ViewBuilder private var sign: some View {
        if let sign = face.sign {
            TileSign(sign: sign, isDismissed: false, style: style)
                .opacity(sign == .state(.working) && !isBright ? 0.75 : 1)
        }
    }

    private var name: some View {
        Text(verbatim: face.name).lineLimit(1).transition(.fade(after: 0.15))
    }

    @ViewBuilder private var count: some View {
        if let count = face.count {
            let isMore = face.id == .more(.attention)
            Text(count).fixedSize()
                .foregroundStyle((isMore ? SoftLook.strong : SoftLook.faint).color)
        }
    }

    // MARK: - Its colours

    private var colour: TokenColour {
        switch face.edge {
        case .attention: Look.needsYou
        case .error: Look.failed
        case .new: Look.accent
        case .quiet: SoftLook.quietEdge
        }
    }

    private var fill: some View {
        let ground = SoftLook.sideBar
        let isLit = isPointed || isPressed
        var colours = [isLit ? SoftLook.raised : ground]
        if isOpen {
            colours = [SoftLook.band]
        } else if isUrgent {
            colours = (isLit ? [0.3, 0.14] : [0.2, isTop ? 0.08 : 0.07]).map {
                ground.mixed(with: colour, $0)
            }
        }
        return LinearGradient(
            colors: colours.map(\.color), startPoint: isTop ? .top : .leading,
            endPoint: isTop ? .bottom : .trailing)
    }

    // On every side but the one where the card or the edge of the panel is.
    private var edge: some View {
        let token = outline ?? (isOpen ? Look.controlEdge : Look.hairline)
        let width = style.points(1)
        return Rectangle().strokeBorder(token.color, lineWidth: width)
            .padding(isTop ? .bottom : .trailing, outline == nil ? -width : 0)
            .allowsHitTesting(false)
    }
}

// A new one lights up twice, so it's seen from the corner of an eye. Nothing blinks with Reduce
// motion.
private struct Arrival: View {
    let colour: Color
    @State private var isHere = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion {
            colour
                .keyframeAnimator(initialValue: 0.0, trigger: isHere) { view, opacity in
                    view.opacity(opacity)
                } keyframes: { _ in
                    CubicKeyframe(0.28, duration: 0.6)
                    CubicKeyframe(0, duration: 0.6)
                    CubicKeyframe(0.28, duration: 0.6)
                    CubicKeyframe(0, duration: 0.6)
                }
                .onAppear { isHere = true }
                .allowsHitTesting(false)
        }
    }
}
