// The drawing of the tiles (docs/behaviour/overview.md, "The tiles"). It only draws what the
// scene says: OverviewListView has the pointer and the keyboard, and in Settings there's neither.
import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import SwiftUI

package struct TilesCanvas: View {
    let scene: TilesScene
    // What a screen reader's press does, and its menu.
    var press: (TilesScene.Target) -> Void = { _ in }
    var menu: (OverviewSpot) -> Void = { _ in }

    package var body: some View {
        let style = PanelStyle(metrics: scene.metrics, transparency: 0, isSoft: true)
        // Only a panel that hasn't even room for the headings scrolls as a whole.
        let isWhole = scene.layout.scroll.map { $0.kind == nil } ?? false
        let up = -style.points(scene.offset)
        ZStack(alignment: .topLeading) {
            SoftLook.field.color
            ZStack(alignment: .topLeading) {
                ForEach(scene.tiles) { face in
                    let heading = TilesScene.Target.heading(face.id.kind)
                    TileView(face: face, isPointed: scene.pointed == heading, style: style)
                        .accessibilityAction { press(heading) }
                        .place(face.tile.rect, style)
                        .transition(.fade(after: face.wait))
                }
            }
            .offset(y: isWhole ? up : 0)
            ZStack(alignment: .topLeading) {
                ForEach(scene.rows) { face in row(face, style) }
                if let button = scene.button {
                    AllButton(
                        words: button.kind.textForAll, isPointed: scene.pointed == button.target,
                        style: style
                    )
                    .accessibilityAction { press(button.target) }
                    .place(button.rect, style)
                    .transition(.fade(in: 0.17, after: 0.21))
                }
            }
            .offset(y: up)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(Clip(rect: scene.clip.map(style.metrics.points)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Overview")
    }

    private func row(_ face: TilesScene.RowFace, _ style: PanelStyle) -> some View {
        let isSelected = face.id == scene.selected.map(TilesScene.Target.spot)
        return TileRowView(
            face: face, isPointed: scene.pointed == face.id, isPressed: scene.pressed == face.id,
            edge: isSelected ? (scene.hasKeyboard ? SoftLook.strong : SoftLook.faint) : nil,
            style: style
        )
        .equatable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { press(face.id) }
        .accessibilityAction(.showMenu) { if case .spot(let spot) = face.id { menu(spot) } }
        .place(face.row.rect, style)
        .transition(.fade(after: face.wait))
    }

    // Everything, or only what's in a rect.
    private struct Clip: Shape {
        var rect: CGRect?
        func path(in area: CGRect) -> Path { Path(rect ?? area.insetBy(dx: -10_000, dy: -10_000)) }
    }
}

extension View {
    func place(_ rect: LayoutRect, _ style: PanelStyle) -> some View {
        let rect = style.metrics.points(rect)
        return frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .offset(x: rect.minX, y: rect.minY)
    }
}

// MARK: - A tile

private struct TileView: View {
    let face: TilesScene.TileFace
    let isPointed: Bool
    let style: PanelStyle

    var body: some View {
        let kind = face.id.kind
        let isBright = isPointed || kind == .attention || kind == .newResponse
        let label = face.tile.isLarge ? "Smaller" : "Larger"
        HStack(spacing: style.points(8)) {
            Text(TilesScene.title(kind, face.count))
                .font(style.font(.name, weight: .semibold))
                .tracking(style.points(Look.Role.name.tracking))
                .lineLimit(1)
                .foregroundStyle((isBright ? SoftLook.strong : SoftLook.second).color)
            Spacer(minLength: 0)
            SizeGlyph(isLarge: face.tile.isLarge)
                .stroke(lineWidth: style.points(1.3))
                .frame(width: style.points(10), height: style.points(10))
                .foregroundStyle((isPointed ? SoftLook.strong : SoftLook.faint).color)
                .opacity(isPointed ? 1 : 0.6)
        }
        .padding(.leading, style.points(12)).padding(.trailing, style.points(9))
        .padding(.top, style.points(2))
        .frame(height: style.points(TileLayout.Metrics.title))
        .background(TipAnchor(text: label, side: .top))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Self.fill(kind, tint: face.tint).color)
        .overlay { Rectangle().strokeBorder(Self.edge(kind).color, lineWidth: style.points(1)) }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TilesScene.title(kind, face.count))
        .accessibilityHint(label)
        .accessibilityAddTraits([.isHeader, .isButton])
    }

    static func fill(_ kind: TileKind, tint: Double) -> TokenColour {
        switch kind {
        case .attention: SoftLook.sideBar.mixed(with: Look.needsYou, tint)
        case .newResponse: SoftLook.sideBar.mixed(with: Look.new, tint)
        case .working, .pulls: SoftLook.band
        case .idle, .parked, .dismissed: SoftLook.quietTile
        }
    }

    static func edge(_ kind: TileKind) -> TokenColour {
        switch kind {
        case .attention: Look.needsYou.opacity(0.42)
        case .newResponse: Look.new.opacity(0.42)
        case .working, .pulls, .idle, .parked, .dismissed: Look.hairline
        }
    }
}

// Two arrows that point away from each other, or at each other.
private struct SizeGlyph: Shape {
    let isLarge: Bool

    func path(in rect: CGRect) -> Path {
        let lines: [[(Double, Double)]] =
            isLarge
            ? [
                [(9, 4), (6, 4), (6, 1)], [(1, 6), (4, 6), (4, 9)], [(6, 4), (9, 1)],
                [(4, 6), (1, 9)],
            ]
            : [
                [(6, 1), (9, 1), (9, 4)], [(4, 9), (1, 9), (1, 6)], [(9, 1), (5.8, 4.2)],
                [(1, 9), (4.2, 5.8)],
            ]
        var path = Path()
        for line in lines { path.addLines(line.map { CGPoint(x: $0.0, y: $0.1) }) }
        return path.applying(CGAffineTransform(scaleX: rect.width / 10, y: rect.height / 10))
    }
}

// "Mark all as read" for the new responses, or "Dismiss all" for the pull requests.
private struct AllButton: View {
    let words: String
    let isPointed: Bool
    let style: PanelStyle

    var body: some View {
        Text(words)
            .font(style.font(.name, weight: .medium))
            .tracking(style.points(Look.Role.name.tracking))
            .fixedSize()
            .foregroundStyle((isPointed ? SoftLook.strong : SoftLook.text).color)
            .padding(.horizontal, style.points(10))
            .frame(height: style.points(24))
            .background((isPointed ? SoftLook.raisedMore : SoftLook.raised).color)
            .overlay {
                Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words)
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - A row

struct TileRowView: View, @MainActor Equatable {
    let face: TilesScene.RowFace
    let isPointed: Bool
    let isPressed: Bool
    // Round the selected one.
    let edge: TokenColour?
    let style: PanelStyle

    static let eye = 12.0
    static let eyeGap = 6.0

    static func == (one: Self, two: Self) -> Bool {
        one.face == two.face && one.isPointed == two.isPointed && one.isPressed == two.isPressed
            && one.edge == two.edge && one.style.metrics == two.style.metrics
    }

    private var kind: TileKind { face.row.kind }
    private var isUrgent: Bool { kind == .attention }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let line = face.line {
                first(line)
                if face.row.lines > 0, !line.text.isEmpty {
                    text(line).id(TextID(line, face.row)).transition(.fade(after: 0.21))
                }
            } else if case .more(let count) = face.row.content {
                Text("\(count) more")
                    .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
                    .foregroundStyle((isPointed ? SoftLook.strong : SoftLook.faint).color)
                    .frame(height: style.points(18))
                    .padding(.leading, style.points(23))
            }
        }
        .padding(.horizontal, style.points(12)).padding(.top, style.points(4))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(isPressed ? 0.1 : isPointed ? 0.06 : 0))
        .overlay {
            if let edge { Rectangle().strokeBorder(edge.color, lineWidth: style.points(1)) }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
    }

    private var spoken: String {
        if case .more(let count) = face.row.content { return "\(count) more" }
        return face.line?.spoken ?? ""
    }

    // MARK: - The first line

    private func first(_ line: OverviewLine) -> some View {
        HStack(spacing: style.points(9)) {
            TileSign(sign: line.sign, isDismissed: line.isDismissed, style: style)
                .foregroundStyle(nameColour.color)
            // The two of them have all the room up to the next one, without a spacer, as that would
            // take a gap from the name.
            HStack(spacing: style.points(9)) {
                name(line).layoutPriority(1)
                if face.row.hasProject, !line.project.isEmpty {
                    Text(verbatim: line.project).lineLimit(1).foregroundStyle(second)
                        .transition(late)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if face.row.hasContext, !line.isDismissed, let context = line.context, context >= 70 {
                Text("\(context)%").font(style.font(.second)).fixedSize()
                    .foregroundStyle(Look.failed.color)
                    .background(TipAnchor(text: FixedTexts.context("\(context)%"), side: .top))
                    .transition(late)
            }
            if face.row.hasAge, !line.age.isEmpty {
                Text(line.age).fixedSize().foregroundStyle(second).transition(late)
            }
        }
        .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
        .frame(height: style.points(18))
    }

    private func name(_ line: OverviewLine) -> some View {
        HStack(spacing: style.points(Self.eyeGap)) {
            Text(verbatim: line.name)
                .font(style.font(.name, weight: isUrgent ? .semibold : .regular))
                .foregroundStyle(nameColour.color)
                .lineLimit(1)
            if let watch = line.watch {
                ButtonIcon(icon: .eye, size: style.points(Self.eye))
                    .foregroundStyle(watch.token.color)
            }
        }
    }

    // For what a row only has when it gets wider.
    private var late: AnyTransition { .fade(in: 0.17, after: 0.19) }

    private var nameColour: TokenColour {
        switch kind {
        case .attention: Look.strong
        case .newResponse: SoftLook.strong
        case .working, .pulls: isPointed ? SoftLook.strong : SoftLook.text
        case .idle, .parked, .dismissed: SoftLook.second
        }
    }

    private var second: Color {
        isUrgent ? .white.opacity(0.58) : SoftLook.faint.color
    }

    // MARK: - Its text

    // Another text, or the same one with other line breaks, fades in at its new place. What a tool
    // does changes all the time, so that's just there.
    private struct TextID: Hashable {
        var text: String?
        var width: Double
        var lines: Int
        var hasChoices: Bool

        init(_ line: OverviewLine, _ row: TileLayout.Row) {
            text = row.kind == .working ? nil : line.text
            width = row.rect.w
            lines = row.lines
            hasChoices = row.hasChoices
        }
    }

    private func text(_ line: OverviewLine) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: line.text)
                .font(style.font(line.isCode ? .code : .prose))
                .lineHeight(.exact(points: style.points(18)))
                .lineLimit(face.row.lines)
                .foregroundStyle(kind == .working ? SoftLook.faint.color : .white.opacity(0.85))
            if face.row.hasChoices {
                ForEach(Array(line.choices.enumerated()), id: \.offset) { _, choice in
                    HStack(spacing: style.points(7)) {
                        Rectangle().frame(width: style.points(5), height: style.points(1))
                        Text(verbatim: choice).font(style.font(.prose)).lineLimit(1)
                    }
                    .frame(height: style.points(18))
                    .foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        // It has its new width at once, so nothing wraps again on the way.
        .frame(
            width: max(0, style.points(face.row.rect.w - TileLayout.Metrics.sides)),
            alignment: .leading
        )
        .padding(.top, style.points(2))
        .padding(.leading, style.points(23))
    }
}

struct TileSign: View {
    let sign: OverviewLine.Sign
    let isDismissed: Bool
    let style: PanelStyle
    // The one of Selected Item turns while its session works.
    var turns = false

    var body: some View {
        Group {
            switch sign {
            case .state(let sign):
                ActivitySign(sign: sign, style: style, isDismissed: isDismissed, turns: turns)
            case .newResponse:
                Look.new.color.frame(width: style.points(7), height: style.points(7))
            case .pulls(.review): ButtonIcon(icon: .gitPullRequest, size: style.points(14))
            case .dismissed: ButtonIcon(icon: .eyeOff, size: style.points(14))
            case .pulls(.failedChecks):
                ActivitySign(sign: .error, style: style, isDismissed: isDismissed)
            }
        }
        .frame(width: style.points(14), height: style.points(14))
    }
}
