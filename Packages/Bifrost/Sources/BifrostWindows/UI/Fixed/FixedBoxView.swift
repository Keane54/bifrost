// One box of the Fixed layout (docs/behaviour/windows.md, "The fixed layout"), drawn the way the
// canvas draws a frame without the focus so both modes look like the same app: the panel fill, a
// 1-unit border, the accent top line at 0.35 and, when it has a title, the title bar with its
// 12-unit title. Nothing in Fixed moves, overlaps or closes, so there are no corners, buttons, glow
// or blur. The sessions column and the middle use the same surface with no bar.
import AppKit
import BifrostLayout
import BifrostLook
import QuartzCore

final class FixedBoxView: NSView {
    // The alpha of the accent top line, as an unfocused frame has it.
    static let topLineAlpha = 0.35

    // The title in the bar, or nil for a surface with no bar.
    let title: String?
    // The area under the bar and inside the border, which holds the box's body.
    let content = FixedBodyHost()
    private let fill = FixedPassView()
    private let bar = FixedPassView()
    private let titleText = TitleTextView()
    private let edge = FixedPassView()
    private let topLine = FixedPassView()
    private var metrics: CanvasMetrics
    private var transparency: Int

    init(title: String?, metrics: CanvasMetrics, transparency: Int) {
        self.title = title
        self.metrics = metrics
        self.transparency = transparency
        super.init(frame: .zero)
        wantsLayer = true
        for view in [fill, bar, edge, topLine] { view.wantsLayer = true }
        addSubview(fill)
        content.clipsToBounds = true
        addSubview(content)
        if let title {
            bar.layer?.backgroundColor = ThemeTokens.title.cgColor
            titleText.show(title: title, suffix: nil)
            bar.addSubview(titleText)
            addSubview(bar)
        }
        // The border and the top line go over the body, as they do on a frame.
        edge.layer?.borderColor = ThemeTokens.panelEdge.cgColor
        addSubview(edge)
        var accent = ThemeTokens.accent
        accent.a = Self.topLineAlpha
        topLine.layer?.backgroundColor = accent.cgColor
        addSubview(topLine)
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // The title as it shows, or nil for a box with no bar.
    var titleLabel: NSTextField? { title == nil ? nil : titleText.label }

    // A new Interface scale or Panel transparency.
    func apply(metrics: CanvasMetrics, transparency: Int) {
        guard metrics != self.metrics || transparency != self.transparency else { return }
        self.metrics = metrics
        self.transparency = transparency
        restyle()
    }

    private func restyle() {
        titleText.apply(
            font: Fonts.ui(metrics.points(TitleBarView.textSize), weight: .regular),
            textInset: metrics.points(TitleBarView.textInset),
            lineHeight: metrics.points(TitleBarView.lineHeight))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.layer?.backgroundColor = ThemeTokens.panel(transparency: transparency).cgColor
        edge.layer?.borderWidth = metrics.points(FrameView.border)
        CATransaction.commit()
        placeParts()
    }

    // The parts follow the size at once, so the body has its new size before anything reads it,
    // as a chat terminal does when the shell syncs the chats straight after an update.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeParts()
    }

    override func layout() {
        super.layout()
        placeParts()
    }

    private func placeParts() {
        let w = bounds.width
        let h = bounds.height
        let border = metrics.points(FrameView.border)
        let barHeight = title == nil ? 0 : metrics.points(Geometry.titleHeight)
        let leading = metrics.points(TitleBarView.leadingSpace)
        let trailing = metrics.points(TitleBarView.trailingSpace)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds
        edge.frame = bounds
        topLine.frame = CGRect(x: 0, y: 0, width: w, height: border)
        bar.frame = CGRect(x: border, y: border, width: max(0, w - border * 2), height: barHeight)
        titleText.frame = CGRect(
            x: leading, y: 0, width: max(0, bar.frame.width - leading - trailing),
            height: barHeight)
        content.frame = CGRect(
            x: border, y: border + barHeight, width: max(0, w - border * 2),
            height: max(0, h - barHeight - border * 2))
        CATransaction.commit()
    }
}

// The holder of one body: the body fills it and follows its size. Showing another body, or nil,
// takes the old one out of the window without a release, as a frame does with the body of a tab
// that isn't active any more.
final class FixedBodyHost: NSView {
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ body: NSView?) {
        for view in subviews where view !== body { view.removeFromSuperview() }
        guard let body, body.superview !== self else { return }
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
    }
}

// A part of the look that takes no pointer input.
private final class FixedPassView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}
