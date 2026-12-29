// The sign before a state, 14 units square: the turning icon for work in progress, and a small
// drawing for the rest. What asks is yellow and an error is red, wherever it shows.
import AppKit
import BifrostLook
import SwiftUI

struct ActivitySign: View {
    let sign: ActivityWords.Sign
    let style: PanelStyle
    // One that somebody dismissed has the outline of its sign, in grey.
    var isDismissed = false
    // In the tiles it stands still.
    var turns = true

    var body: some View {
        Group {
            if sign == .working, turns {
                TurningSign(size: style.points(Self.side), colour: Look.text)
            } else {
                Canvas { context, size in
                    context.scaleBy(x: size.width / Self.side, y: size.height / Self.side)
                    draw(&context)
                }
            }
        }
        .frame(width: style.points(Self.side), height: style.points(Self.side))
        .accessibilityHidden(true)
    }

    private static let side = 14.0

    private func draw(_ context: inout GraphicsContext) {
        let whole = Path(CGRect(x: 1, y: 1, width: 12, height: 12))
        let edge = Path(CGRect(x: 1.7, y: 1.7, width: 10.6, height: 10.6))
        let line = StrokeStyle(lineWidth: 1.3)
        let quiet = GraphicsContext.Shading.color(Look.second.color)
        let red = GraphicsContext.Shading.color(Look.failed.color)
        let mark = isDismissed ? quiet : GraphicsContext.Shading.color(Look.page.color)
        switch sign {
        case .working:
            for ray in 0..<8 {
                var turned = context
                turned.translateBy(x: 7, y: 7)
                turned.rotate(by: .degrees(Double(ray) * 45))
                turned.stroke(
                    Self.path([(0, -5.5), (0, -3.3)]),
                    with: .color(SoftLook.text.opacity(0.7).color), style: line)
            }
        case .waiting:
            context.stroke(edge, with: quiet, style: line)
            context.stroke(Self.path([(7, 4.2), (7, 7), (9, 8.6)]), with: quiet, style: line)
        case .asks:
            if isDismissed {
                context.stroke(edge, with: quiet, style: line)
            } else {
                context.fill(whole, with: .color(Look.needsYou.color))
            }
            var hook = Path()
            hook.move(to: CGPoint(x: 5.3, y: 5.3))
            hook.addCurve(
                to: CGPoint(x: 8.7, y: 5.3), control1: CGPoint(x: 5.4, y: 3.3),
                control2: CGPoint(x: 8.7, y: 3.3))
            hook.addCurve(
                to: CGPoint(x: 7, y: 8), control1: CGPoint(x: 8.7, y: 6.6),
                control2: CGPoint(x: 7, y: 6.5))
            context.stroke(hook, with: mark, style: line)
            context.stroke(Self.path([(7, 9.8), (7, 11.1)]), with: mark, style: line)
        case .error:
            if isDismissed {
                context.stroke(edge, with: quiet, style: line)
            } else {
                context.fill(whole, with: red)
            }
            context.stroke(Self.path([(4.8, 4.8), (9.2, 9.2)]), with: mark, style: line)
            context.stroke(Self.path([(9.2, 4.8), (4.8, 9.2)]), with: mark, style: line)
        case .finished:
            context.stroke(Self.path([(4.7, 7), (9.3, 7)]), with: quiet, style: line)
        case .interrupted:
            context.fill(Path(CGRect(x: 3, y: 3, width: 8, height: 8)), with: quiet)
        case .unknown:
            context.stroke(
                edge, with: quiet, style: StrokeStyle(lineWidth: 1.3, dash: [2.2, 1.9]))
        case .parked:
            let faint = GraphicsContext.Shading.color(Look.faint.color)
            context.stroke(Self.path([(4.5, 3), (4.5, 11)]), with: faint, style: line)
            context.stroke(Self.path([(9.5, 3), (9.5, 11)]), with: faint, style: line)
        }
    }

    private static func path(_ points: [(Double, Double)]) -> Path {
        Path { $0.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }) }
    }
}

// The app's loader, turning. macOS turns the layer by itself, so fifteen of them cost Bifrost
// nothing, where TurningIcon draws each one again for every frame.
struct TurningSign: NSViewRepresentable {
    let size: CGFloat
    let colour: TokenColour
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> TurningSignView { TurningSignView() }

    func updateNSView(_ view: TurningSignView, context: Context) {
        view.show(size: size, colour: colour, isStill: reduceMotion)
    }
}

@MainActor
final class TurningSignView: NSView {
    static let key = "turn"
    // The time of one turn, as TurningIcon has it.
    static let turn: TimeInterval = 1

    private let icon = CALayer()
    private var shown: (size: CGFloat, colour: TokenColour, scale: CGFloat)?
    private var isStill = false
    private var placing: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    var isTurning: Bool { icon.animation(forKey: Self.key) != nil }

    func show(size: CGFloat, colour: TokenColour, isStill: Bool) {
        self.isStill = isStill
        draw(size: size, colour: colour)
        turnIfSeen()
    }

    private func draw(size: CGFloat, colour: TokenColour) {
        let scale = window?.backingScaleFactor ?? 2
        guard shown?.size != size || shown?.colour != colour || shown?.scale != scale
        else { return }
        shown = (size, colour, scale)
        let template = Icons.image(.loader)
        let picture = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            template.draw(in: rect)
            colour.nsColor.set()
            rect.fill(using: .sourceIn)
            return true
        }
        icon.contentsScale = scale
        icon.contents = picture.layerContents(forContentsScale: scale)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = shown?.size ?? 0
        icon.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        icon.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        turnOncePlaced()
    }

    // MARK: - Only while somebody can see it

    // The window is in view, and the sign isn't scrolled away or in a tab at the back.
    private var isSeen: Bool {
        guard let window, window.occlusionState.contains(.visible) else { return false }
        // The visible rectangle is what the scroll view shows, also where this view isn't.
        return !isHiddenOrHasHiddenAncestor && visibleRect.intersects(bounds)
    }

    // A new line gets its place in the list after its sign does its layout, and nothing tells the
    // sign about that, so it looks again a moment later.
    private func turnOncePlaced() {
        turnIfSeen()
        guard placing == nil else { return }
        placing = Task { [weak self] in
            self?.placing = nil
            self?.turnIfSeen()
        }
    }

    private func turnIfSeen() {
        guard isSeen, !isStill else { return icon.removeAnimation(forKey: Self.key) }
        guard !isTurning else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = Self.turn
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        // They all count from the same moment, so they turn together and don't jump on a scroll.
        turn.beginTime = Self.start
        // Smooth enough for something this small, at a quarter of the frames of a fast screen.
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        icon.add(turn, forKey: Self.key)
    }

    private static let start: CFTimeInterval = 1
    private static let watched = [
        NSWindow.didChangeOcclusionStateNotification, NSView.boundsDidChangeNotification,
        NSView.frameDidChangeNotification,
    ]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopWatching()
        if let window {
            watch(NSWindow.didChangeOcclusionStateNotification, window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                watch(NSView.boundsDidChangeNotification, clip)
                // The text above the list got longer or shorter.
                if let content = clip.documentView {
                    content.postsFrameChangedNotifications = true
                    watch(NSView.frameDidChangeNotification, content)
                }
            }
            if let shown { draw(size: shown.size, colour: shown.colour) }
        }
        turnOncePlaced()
    }

    override func viewDidHide() {
        super.viewDidHide()
        turnIfSeen()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        turnIfSeen()
    }

    private func watch(_ name: Notification.Name, _ object: AnyObject) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(somethingMoved), name: name, object: object)
    }

    // AppKit posts these on the main thread.
    @objc private func somethingMoved() { turnOncePlaced() }

    private func stopWatching() {
        let center = NotificationCenter.default
        for name in Self.watched { center.removeObserver(self, name: name, object: nil) }
    }
}
