// The sessions inside an Overview, next to its list (docs/behaviour/windows.md, "Sessions in the
// Overview"): the tabs with the session in front, and up to two sessions beside them. The layout
// says which ones and OverviewRoom where, so this only shows them, and gives a press on them to the
// canvas.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import Observation
import SwiftUI

final class SessionPanes: NSView {
    weak var canvas: CanvasView?
    private(set) var overview = PanelID.overview(1)
    private(set) var panes: [SessionPane] = []
    let line = PaneDivider()

    override init(frame: NSRect) {
        super.init(frame: frame)
        line.isHidden = true
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    // What isn't on a session or on the line is somebody else's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    // focus is the one with the keyboard, or nil.
    func show(
        _ sessions: OverviewSessions, of overview: PanelID, heads: [PanelID: SessionHead],
        focus: PanelID?, metrics: CanvasMetrics
    ) {
        self.overview = overview
        line.panes = self
        let shown = sessions.shown
        while panes.count < shown.count {
            let pane = SessionPane()
            pane.panes = self
            pane.header.panes = self
            panes.append(pane)
            addSubview(pane, positioned: .below, relativeTo: line)
        }
        // A body goes to its new place before the old one goes (removeOtherBodies).
        for pane in panes[shown.count...] { pane.panel = nil }
        for (pane, panel) in zip(panes, shown) {
            pane.panel = panel
            pane.hasFocus = panel == focus
            pane.metrics = metrics
            let isTabs = pane === panes[0]
            pane.header.show(
                (isTabs ? sessions.tabs : [panel]).map {
                    heads[$0] ?? SessionHead(panel: $0, name: "")
                }, front: panel, isTabs: isTabs, metrics: metrics)
        }
    }

    // The body of each session that shows, in its place.
    func show(bodies: (PanelID) -> NSView) {
        for pane in panes {
            if let panel = pane.panel { pane.show(body: bodies(panel)) } else { pane.leave() }
        }
    }

    func removeOtherBodies() {
        for pane in panes { pane.removeOtherBodies() }
        for pane in panes where pane.panel == nil { pane.removeFromSuperview() }
        panes.removeAll { $0.panel == nil }
    }

    func place(_ room: OverviewRoom?, align: (LayoutRect) -> CGRect) {
        for pane in panes {
            guard let rect = room?.panes.first(where: { $0.panel == pane.panel })?.rect else {
                continue
            }
            pane.frame = align(rect)
            // Each has a line where it meets the one before it, or the tiles above it.
            pane.edge =
                pane !== panes.first ? (room?.isStacked == true ? .top : .left) : nil
        }
        line.isHidden = room?.line == nil
        guard let room, let rect = room.line, let canvas else { return }
        let half = canvas.metrics.points(4)
        line.isAcross = room.tilesAreAbove
        line.frame = align(rect).insetBy(
            dx: room.tilesAreAbove ? 0 : -half, dy: room.tilesAreAbove ? -half : 0)
        line.thickness = canvas.metrics.points(1)
    }

    // Where one of them is, in this view.
    func rect(of panel: PanelID) -> CGRect? { panes.first { $0.panel == panel }?.frame }

    override func accessibilityChildren() -> [Any]? {
        panes.flatMap { [$0.header] + ($0.body.map { [$0] } ?? []) }
    }
}

// MARK: - One session

final class SessionPane: NSView {
    enum Edge { case left, top }

    weak var panes: SessionPanes?
    var panel: PanelID?
    let header = SessionHeader()
    private(set) var body: NSView?
    private let host = NSView()
    // The line at the edge, and the one above the session that has the keyboard.
    private let edgeLine = NSView()
    private let focusLine = NSView()
    var edge: Edge? { didSet { if edge != oldValue { needsLayout = true } } }
    var hasFocus = false { didSet { focusLine.isHidden = !hasFocus } }
    var metrics = CanvasMetrics(interfaceScale: 100) {
        didSet { if metrics != oldValue { needsLayout = true } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = SoftLook.page.cgColor
        clipsToBounds = true
        host.clipsToBounds = true
        addSubview(host)
        addSubview(header)
        for (line, colour) in [(edgeLine, Look.controlEdge), (focusLine, Look.accent)] {
            line.wantsLayer = true
            line.layer?.backgroundColor = colour.cgColor
            line.isHidden = true
            addSubview(line)
        }
        addGestureRecognizer(
            FocusPress { [weak self] in
                guard let self, let panel else { return }
                panes?.canvas?.model.apply(.activate(panel))
            })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    func show(body: NSView) {
        if body.superview !== host {
            body.frame = host.bounds
            body.autoresizingMask = [.width, .height]
            host.addSubview(body)
        }
        self.body = body
    }

    func leave() { body = nil }

    func removeOtherBodies() {
        for view in host.subviews where view !== body { view.removeFromSuperview() }
    }

    override func layout() {
        super.layout()
        let unit = metrics.points(1)
        let title = metrics.points(Geometry.titleHeight)
        let left = edge == .left ? unit : 0
        let top = edge == .top ? unit : 0
        let width = max(0, bounds.width - left)
        header.frame = CGRect(x: left, y: top, width: width, height: title)
        host.frame = CGRect(
            x: left, y: top + title, width: width, height: max(0, bounds.height - top - title))
        edgeLine.isHidden = edge == nil
        edgeLine.frame = CGRect(
            x: 0, y: 0, width: edge == .left ? unit : bounds.width,
            height: edge == .left ? bounds.height : unit)
        focusLine.frame = CGRect(x: 0, y: 0, width: bounds.width, height: unit)
    }
}

// MARK: - The line

// Between the tiles and the sessions. It's thin, and a bit more around it takes the pointer.
final class PaneDivider: NSView {
    weak var panes: SessionPanes?
    // Below the tiles, and not beside them.
    var isAcross = false {
        didSet { if isAcross != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    var thickness: CGFloat = 1 { didSet { needsLayout = true } }
    private let drawn = NSView()
    private var isPointed = false { didSet { paint() } }
    private var isDragged = false { didSet { paint() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawn.wantsLayer = true
        addSubview(drawn)
        paint()
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private func paint() {
        let colour = isPointed || isDragged ? Look.accent : Look.controlEdge
        drawn.layer?.backgroundColor = colour.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }

    override func layout() {
        super.layout()
        drawn.frame =
            isAcross
            ? CGRect(x: 0, y: bounds.midY, width: bounds.width, height: thickness)
            : CGRect(x: bounds.midX, y: 0, width: thickness, height: bounds.height)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isAcross ? .rowResize : .columnResize)
    }

    override func mouseEntered(with event: NSEvent) { isPointed = true }
    override func mouseExited(with event: NSEvent) { isPointed = false }

    override func mouseDown(with event: NSEvent) { isDragged = true }
    override func mouseUp(with event: NSEvent) { isDragged = false }

    override func mouseDragged(with event: NSEvent) {
        guard let panes, let canvas = panes.canvas else { return }
        let point = panes.convert(event.locationInWindow, from: nil)
        let unit = canvas.metrics.points(1)
        var size = canvas.model.layout.inside[panes.overview]?.tiles ?? TilesSize()
        if isAcross {
            size.height = OverviewRoom.tilesHeight(
                Double(point.y / unit), in: Double(panes.bounds.height / unit))
        } else {
            size.width = OverviewRoom.tilesWidth(
                Double((panes.bounds.width - point.x) / unit),
                in: Double(panes.bounds.width / unit))
        }
        canvas.model.apply(.sizeTiles(panes.overview, size))
    }

    override func isAccessibilityElement() -> Bool { false }
}

// MARK: - A header

// The tabs, or the title of a session beside them. The drawing is SwiftUI, and the pointer is here,
// as a press can become a drag.
final class SessionHeader: NSView {
    @MainActor
    @Observable
    final class Shown {
        var heads: [SessionHead] = []
        var widths: [Double] = []
        var front: PanelID?
        var isTabs = true
        var pointed: Part?
        var metrics = CanvasMetrics(interfaceScale: 100)
    }

    enum Part: Hashable {
        case tab(PanelID), close(PanelID)
        // The folder of a title.
        case tuck(PanelID)
    }

    weak var panes: SessionPanes?
    let shown = Shown()
    private let host: PassiveHostingView<SessionHeaderView>
    private let measures = TileMeasures()
    private var pressed: Part?
    private var press: SessionPress?

    init() {
        host = PassiveHostingView(rootView: SessionHeaderView(shown: shown))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.rootView = SessionHeaderView(shown: shown) { [weak self] in self?.act($0) }
        addSubview(host)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ heads: [SessionHead], front: PanelID, isTabs: Bool, metrics: CanvasMetrics) {
        let isSame = heads == shown.heads && front == shown.front && isTabs == shown.isTabs
        guard !isSame || metrics != shown.metrics else { return }
        // Tabs that come, go or change places slide. Another name doesn't.
        let slides =
            isTabs && shown.isTabs && !shown.widths.isEmpty
            && heads.map(\.panel) != shown.heads.map(\.panel)
        Movement.run(Movement.row, slides: slides) {
            shown.metrics = metrics
            shown.isTabs = isTabs
            shown.front = front
            shown.heads = heads
            measure()
        }
    }

    private func measure() {
        guard shown.isTabs else { return shown.widths = [] }
        let wanted = measures.measure {
            shown.heads.map { SessionHeaderView.tabSides + measures.width($0.name) }
        }
        let widths = SessionTabs.widths(
            wanted, in: Double(bounds.width / shown.metrics.points(1)))
        if widths != shown.widths { shown.widths = widths }
    }

    override func layout() {
        super.layout()
        host.frame = bounds
        Movement.run(0, slides: false) { measure() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }

    // MARK: - The pointer

    private func part(at windowPoint: NSPoint) -> Part? {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return nil }
        let unit = shown.metrics.points(1)
        let x = Double(point.x / unit)
        guard shown.isTabs else {
            guard let panel = shown.heads.first?.panel else { return nil }
            // The two buttons at the right, 22 wide with 7 between them.
            let right = Double(bounds.width / unit) - 6 - x
            if (0..<22).contains(right) { return .close(panel) }
            if (29..<51).contains(right) { return .tuck(panel) }
            return .tab(panel)
        }
        var left = 0.0
        for (head, width) in zip(shown.heads, shown.widths) {
            defer { left += width }
            guard x >= left, x < left + width else { continue }
            let isOnClose = x >= left + width - 3 - 20 && x < left + width - 3
            return isOnClose ? .close(head.panel) : .tab(head.panel)
        }
        return nil
    }

    private func hover(_ part: Part?) { if part != shown.pointed { shown.pointed = part } }

    override func mouseMoved(with event: NSEvent) { hover(part(at: event.locationInWindow)) }
    override func mouseEntered(with event: NSEvent) { hover(part(at: event.locationInWindow)) }
    override func mouseExited(with event: NSEvent) { hover(nil) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        pressed = part(at: event.locationInWindow)
        if case .tab(let panel) = pressed { press = SessionPress(event, on: panel) }
    }

    override func mouseDragged(with event: NSEvent) {
        _ = press?.move(event, on: panes?.canvas)
    }

    override func mouseUp(with event: NSEvent) {
        let isDrag = press?.end(on: panes?.canvas) ?? false
        press = nil
        defer { pressed = nil }
        guard !isDrag, let pressed, part(at: event.locationInWindow) == pressed else { return }
        act(pressed)
        hover(part(at: event.locationInWindow))
    }

    // The menu of the row it has in the list.
    override func rightMouseDown(with event: NSEvent) {
        guard case .tab(let panel) = part(at: event.locationInWindow),
            case .chat(let session) = panel
        else { return }
        panes?.canvas?.overviews?.showMenu(
            of: session.text, at: convert(event.locationInWindow, from: nil), in: self)
    }

    private func act(_ part: Part) {
        guard let model = panes?.canvas?.model else { return }
        switch part {
        case .tab(let panel): model.apply(.activate(panel))
        case .close(let panel): model.apply(.close(panel))
        case .tuck(let panel): model.apply(.tab(panel))
        }
    }
}

struct SessionHeaderView: View {
    let shown: SessionHeader.Shown
    var act: (SessionHeader.Part) -> Void = { _ in }

    // A tab without its name: the space at both sides, the sign and Close, with a space between.
    static let tabSides = 10.0 + 14 + 7 + 7 + 20 + 3

    var body: some View {
        let style = PanelStyle(metrics: shown.metrics, transparency: 0, isSoft: true)
        ZStack(alignment: .bottomLeading) {
            SoftLook.raised.color
            Look.hairline.color.frame(height: style.points(1))
            HStack(spacing: 0) {
                if shown.isTabs {
                    ForEach(Array(zip(shown.heads, shown.widths)), id: \.0.panel) { head, width in
                        tab(head, style).frame(width: style.points(width), alignment: .leading)
                            .transition(.fade(after: 0.1))
                    }
                } else if let head = shown.heads.first {
                    title(head, style)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .clipped()
    }

    private func tab(_ head: SessionHead, _ style: PanelStyle) -> some View {
        let isFront = head.panel == shown.front
        let isPointed =
            shown.pointed == .tab(head.panel) || shown.pointed == .close(head.panel)
        let colour = isFront || isPointed ? SoftLook.strong : SoftLook.second
        return HStack(spacing: style.points(7)) {
            sign(head, style)
            // No Spacer, as the space beside one would come out of the name.
            name(head, colour, style).frame(maxWidth: .infinity, alignment: .leading)
            Cross(isPointed: shown.pointed == .close(head.panel), side: 20, style: style)
                .opacity(isFront || isPointed ? 1 : 0)
        }
        .padding(.leading, style.points(10)).padding(.trailing, style.points(3))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isFront { SoftLook.page.color } else if isPointed { Color.white.opacity(0.04) }
        }
        .overlay(alignment: .trailing) { Look.hairline.color.frame(width: style.points(1)) }
        .background(TipAnchor(text: head.name, side: .top))
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(head.name)
        .accessibilityAddTraits(isFront ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { act(.tab(head.panel)) }
        .accessibilityAction(named: "Close") { act(.close(head.panel)) }
    }

    private func title(_ head: SessionHead, _ style: PanelStyle) -> some View {
        HStack(spacing: style.points(7)) {
            sign(head, style)
            name(head, SoftLook.strong, style).layoutPriority(1)
            Text(verbatim: head.project).lineLimit(1)
                .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
                .foregroundStyle(SoftLook.faint.color)
            Spacer(minLength: 0)
            let isOnFolder = shown.pointed == .tuck(head.panel)
            ButtonIcon(icon: .folder, size: style.points(13))
                .foregroundStyle((isOnFolder ? SoftLook.strong : SoftLook.second).color)
                .frame(width: style.points(22), height: style.points(22))
                .background(Color.white.opacity(isOnFolder ? 0.08 : 0))
                .background(TipAnchor(text: "Move to tabs", side: .top))
                .accessibilityElement()
                .accessibilityLabel("Move to tabs")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { act(.tuck(head.panel)) }
            Cross(isPointed: shown.pointed == .close(head.panel), side: 22, style: style)
                .accessibilityElement()
                .accessibilityLabel("Close")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { act(.close(head.panel)) }
        }
        .padding(.leading, style.points(10)).padding(.trailing, style.points(6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(head.name)
    }

    @ViewBuilder
    private func sign(_ head: SessionHead, _ style: PanelStyle) -> some View {
        if let sign = head.sign {
            TileSign(sign: sign, isDismissed: head.isDismissed, style: style)
        }
    }

    private func name(_ head: SessionHead, _ colour: TokenColour, _ style: PanelStyle) -> some View
    {
        Text(verbatim: head.name).lineLimit(1)
            .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
            .foregroundStyle(colour.color)
    }
}

// Close, on a tab or a title.
private struct Cross: View {
    let isPointed: Bool
    let side: Double
    let style: PanelStyle

    var body: some View {
        ButtonIcon(icon: .x, size: style.points(12))
            .foregroundStyle((isPointed ? SoftLook.strong : SoftLook.second).color)
            .frame(width: style.points(side), height: style.points(side))
            .background(Color.white.opacity(isPointed ? 0.08 : 0))
    }
}
