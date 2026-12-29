// The small Bifrost over the rows of Settings > Appearance (docs/behaviour/settings.md, "The small
// Bifrost"): the layout and the Overview as they're chosen, with made-up sessions in them. The
// tiles, the folder tabs and the tabs of the sessions are the views that the main window has, at
// two thirds of the size. The rest of the window is only drawn.
//
// Every now and then something happens in it, so you see what moves before you choose. That stops
// while nobody can see it. It takes no clicks and no keys.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// What's chosen in Settings.
package struct LayoutChoice: Equatable, Sendable {
    package var mode: LayoutMode
    package var overview: OverviewLook
    package var metrics: CanvasMetrics

    package init(mode: LayoutMode, overview: OverviewLook, metrics: CanvasMetrics) {
        self.mode = mode
        self.overview = overview
        self.metrics = metrics
    }
}

package struct LayoutPreview: NSViewRepresentable {
    let choice: LayoutChoice

    package init(_ choice: LayoutChoice) { self.choice = choice }

    package func makeNSView(context: Context) -> LayoutPreviewView { LayoutPreviewView() }

    package func updateNSView(_ view: LayoutPreviewView, context: Context) { view.show(choice) }
}

package final class LayoutPreviewView: NSView {
    // Between two things that happen.
    package static let pace = Duration.milliseconds(2_600)

    package let scene = PreviewScene()
    private let host: PassiveHostingView<PreviewPicture>
    package let timer: TimerSlot
    private let now: () -> Date
    private lazy var sight = Sight(of: self) { [weak self] in self?.isSeen($0) }

    package init(
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = { Date() }
    ) {
        timer = TimerSlot(clock: clock)
        self.now = now
        host = PassiveHostingView(rootView: PreviewPicture(scene: scene))
        super.init(frame: .zero)
        host.sizingOptions = []
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    // One picture for a screen reader, as nothing in it is real.
    override package func isAccessibilityElement() -> Bool { true }
    override package func accessibilityRole() -> NSAccessibility.Role? { .image }
    override package func accessibilityLabel() -> String? { "Preview" }
    override package func accessibilityChildren() -> [Any]? { [] }

    package func show(_ choice: LayoutChoice) {
        guard choice != scene.choice else { return }
        scene.show(choice, slides: sight.isSeen)
        // Time to look at it first.
        if timer.isRunning { wait() }
    }

    override package func layout() {
        super.layout()
        host.frame = bounds
        scene.fit(bounds.size)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sight.followWindow()
    }

    override package func viewDidHide() {
        super.viewDidHide()
        sight.look()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        sight.look()
    }

    // It starts over for whoever comes back to it.
    private func isSeen(_ isSeen: Bool) {
        guard isSeen else { return timer.stop() }
        scene.start(now: now().millisecondsSince1970)
        wait()
    }

    private func wait() {
        timer.start(after: Self.pace) { [weak self] in
            guard let self else { return }
            scene.next(now: now().millisecondsSince1970)
            wait()
        }
    }
}

// MARK: - What it shows

@MainActor
@Observable
package final class PreviewScene {
    package private(set) var choice = LayoutChoice(
        mode: .panels, overview: OverviewLook(), metrics: CanvasMetrics(interfaceScale: 100))
    package private(set) var sessions = PreviewSessions(now: 0)
    private(set) var now = 0
    // The room of the Overview, and where it is.
    private(set) var room = OverviewRoom(
        LayoutSize(w: 0, h: 0), list: .tiles, sessions: OverviewSessions(), isStack: false)
    private(set) var frame = LayoutRect(x: 0, y: 0, w: 0, h: 0)
    private(set) var size = LayoutSize(w: 0, h: 0)
    let tiles = TilesScene()
    let tabs = TabsScene()
    let header = SessionHeader.Shown()
    @ObservationIgnored private let measures = TileMeasures()

    var metrics: CanvasMetrics { choice.metrics.small }

    // MARK: - What changes

    func start(now: Int) {
        sessions = PreviewSessions(now: now)
        self.now = now
        update(slides: false)
    }

    func next(now: Int) {
        sessions.next(now: now)
        self.now = now
        update(slides: true)
    }

    // The tabs slide to another place. The tiles, the tabs and Fixed fade into each other.
    func show(_ choice: LayoutChoice, slides: Bool) {
        let isSameKind =
            choice.mode == self.choice.mode && choice.overview.style == self.choice.overview.style
        let isResized = choice.metrics != self.choice.metrics
        Movement.run(isSameKind ? Movement.row : 0.2, slides: slides && !isResized) {
            self.choice = choice
            measureSize()
            place()
        }
        update(slides: slides && isSameKind && !isResized)
    }

    func fit(_ size: CGSize) {
        guard size != points else { return }
        points = size
        measureSize()
        place()
        update(slides: false)
    }

    @ObservationIgnored private var points = CGSize.zero

    private func measureSize() {
        let unit = metrics.points(1)
        size = LayoutSize(w: Double(points.width / unit), h: Double(points.height / unit))
    }

    // The Overview fills the canvas, with one session open in it.
    private func place() {
        let gap = FixedLayoutRules.gap
        frame = LayoutRect(
            x: gap, y: gap, w: max(0, size.w - 2 * gap), h: max(0, size.h - 2 * gap))
        guard let panel else { return }
        room = room(with: [panel])
        // With the tiles above the session there's too little height for the two, so the tiles have
        // all of it.
        if room.tilesAreAbove { room = room(with: []) }
    }

    private func room(with tabs: [PanelID]) -> OverviewRoom {
        OverviewRoom(
            LayoutSize(w: frame.w, h: frame.h), list: choice.overview.list,
            sessions: OverviewSessions(
                tabs: tabs, front: tabs.first, beside: [], tiles: TilesSize()),
            isStack: false)
    }

    var open: SessionRow? { sessions.rows.first { $0.name == PreviewSessions.open } }
    private var panel: PanelID? { open.flatMap { SessionID($0.sessionId) }.map(PanelID.chat) }

    private func update(slides: Bool) {
        guard size.w > 0, let open, let panel else { return }
        header.metrics = metrics
        header.front = panel
        header.heads = [
            SessionHead(panel: panel, name: open.name, sign: OverviewLine(open, now: now).sign)
        ]
        header.widths = measures.measure {
            [SessionHeaderView.tabSides + measures.width(open.name)]
        }
        let list = room.listBody
        let shown = OverviewTiles(rows: sessions.rows, pulls: sessions.pulls)
        let rows = Dictionary(uniqueKeysWithValues: sessions.rows.map { ($0.sessionId, $0) })
        var lines: [OverviewSpot: OverviewLine] = [:]
        for spot in shown.tiles.flatMap(\.spots) {
            lines[spot] = OverviewLine(
                spot, row: { rows[$0] }, starting: [], pulls: sessions.pulls,
                arePullsDismissed: false, now: now)
        }
        // Only the one that shows. The other fades out as it was.
        let area = LayoutSize(w: list.w, h: list.h)
        if choice.overview.style == .tabs {
            tabs.metrics = metrics
            tabs.show(
                shown, lines: lines, problem: nil, in: area, look: choice.overview, slides: slides)
        } else {
            tiles.metrics = metrics
            tiles.show(shown, lines: lines, in: area, large: nil, now: now, slides: slides)
        }
    }
}

// MARK: - The picture

private struct PreviewPicture: View {
    let scene: PreviewScene

    var body: some View {
        let style = PanelStyle(metrics: scene.metrics, transparency: 0, isSoft: true)
        ZStack(alignment: .topLeading) {
            ThemeTokens.bg.color
            switch (scene.choice.mode, scene.choice.overview.style) {
            case (.fixed, _): FixedPicture(scene: scene, style: style).transition(.opacity)
            case (.panels, .tiles):
                PanelsPicture(
                    room: scene.room, frame: scene.frame, header: scene.header, style: style
                ) {
                    TilesCanvas(scene: scene.tiles).fitted()
                }
                .transition(.opacity)
            case (.panels, .tabs):
                PanelsPicture(
                    room: scene.room, frame: scene.frame, header: scene.header, style: style
                ) {
                    TabsCanvas(scene: scene.tabs)
                }
                .transition(.opacity)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

// One Overview with a session in it. It has its places by value, so the one that fades out stays as
// it was.
private struct PanelsPicture<List: View>: View {
    let room: OverviewRoom
    let frame: LayoutRect
    let header: SessionHeader.Shown
    let style: PanelStyle
    @ViewBuilder let list: List

    var body: some View {
        ZStack(alignment: .topLeading) {
            SoftLook.field.color
            if let pane = room.panes.first {
                VStack(spacing: 0) {
                    SessionHeaderView(shown: header)
                        .frame(height: style.points(Geometry.titleHeight))
                    PreviewChat(style: style)
                }
                .background(SoftLook.page.color)
                .overlay(alignment: .top) { Look.accent.color.frame(height: style.points(1)) }
                .place(pane.rect, style)
            }
            if room.hasTitleBar {
                title.place(room.titleBar, style)
            }
            list.place(room.listBody, style)
            if let line = room.line {
                Look.controlEdge.color
                    .place(
                        LayoutRect(
                            x: line.x, y: line.y, w: max(1, line.w), h: max(1, line.h)), style)
            }
            Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
        }
        .place(frame, style)
    }

    private var title: some View {
        HStack(spacing: 0) {
            Text(BuiltInNames.overview)
                .font(style.font(.name, weight: .semibold))
                .foregroundStyle(SoftLook.strong.color)
            Spacer(minLength: 0)
            ButtonIcon(icon: .x, size: style.points(12)).foregroundStyle(SoftLook.second.color)
        }
        .padding(.horizontal, style.points(12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SoftLook.raised.color)
        .overlay(alignment: .bottom) { Look.hairline.color.frame(height: style.points(1)) }
    }
}

// The three columns. The sessions are the lines that Fixed has, and the others are only there to
// show where things go.
private struct FixedPicture: View {
    let scene: PreviewScene
    let style: PanelStyle

    // The chat is only a few lines here, so Reviews can stay in less room than in the window.
    private static let threeColumns = 860.0
    // Usage and Service status have only what's drawn in them here. At the heights of the window
    // there would be no room for a second review.
    private static let usageHeight = 150.0, statusHeight = 126.0

    var body: some View {
        let frames = FixedLayoutRules.frames(
            in: scene.size, rightShows: scene.size.w >= Self.threeColumns)
        ZStack(alignment: .topLeading) {
            box { sessions }.place(frames.sessions, style)
            box(isFront: true) { chat }.place(frames.middle, style)
            if let right = frames.right {
                let (reviews, usage, status) = Self.boxes(in: right)
                box("Reviews") { self.reviews }.place(reviews, style)
                box("Usage") { self.usage }.place(usage, style)
                box("Service status") { self.status }.place(status, style)
            }
        }
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
    }

    private static func boxes(in right: LayoutRect) -> (LayoutRect, LayoutRect, LayoutRect) {
        let gap = FixedLayoutRules.gap
        var (reviews, usage, status) = (right, right, right)
        reviews.h = max(
            Geometry.titleHeight, right.h - usageHeight - statusHeight - 2 * gap)
        usage.y = reviews.y + reviews.h + gap
        usage.h = usageHeight
        status.y = usage.y + usage.h + gap
        status.h = statusHeight
        return (reviews, usage, status)
    }

    private func box(
        _ title: String? = nil, isFront: Bool = false, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .padding(.horizontal, style.points(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: style.points(Geometry.titleHeight))
                    .background(ThemeTokens.title.color)
            }
            content()
        }
        .fitted()
        .background(SoftLook.page.color)
        .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
        .overlay(alignment: .top) {
            ThemeTokens.accent.opacity(isFront ? 1 : 0.35).color.frame(height: style.points(1))
        }
    }

    private var sessions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: style.points(6)) {
                ButtonIcon(icon: .plus, size: style.points(14))
                Text(ActionID.newSession.label)
            }
            .frame(maxWidth: .infinity)
            .frame(height: style.points(28))
            .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
            .padding(style.points(8))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(
                    FixedSessionGroups.groups(scene.sessions.rows, starting: []), id: \.group
                ) { group in
                    SessionGroupTitle(group: group, style: style)
                    ForEach(lines(group)) { line in
                        SessionLine(
                            line: line, selected: line.name == PreviewSessions.open, style: style)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .fitted()
            HStack(spacing: style.points(8)) {
                ButtonIcon(icon: PanelKind.settings.icon, size: style.points(14))
                Text(FixedSessionsModel.settingsLabel)
            }
            .padding(.horizontal, style.points(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: style.points(32))
            .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
        }
    }

    private func lines(_ group: FixedSessionGroup) -> [FixedSessionLine] {
        group.items.compactMap { item in
            guard case .row(let row) = item else { return nil }
            return FixedSessionsModel.line(row, now: scene.now)
        }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            if let row = scene.open {
                HStack(spacing: style.points(8)) {
                    FixedSessionsModel.dot(row).color.clipShape(Circle())
                        .frame(width: style.points(8), height: style.points(8))
                    VStack(alignment: .leading, spacing: style.points(1)) {
                        Text(row.name).font(style.font(13, weight: .semibold))
                        Text(OverviewFormat.projectName(row.cwd))
                            .font(style.font(11)).foregroundStyle(style.dim)
                    }
                    PreviewBar(fraction: 0.41, colour: ThemeTokens.icon(4), style: style)
                        .frame(width: style.points(FixedChatHeader.barWidth))
                    Text("41%").font(style.font(11)).foregroundStyle(style.dim)
                    Spacer(minLength: 0)
                    Text(FixedChatHeader.moreLabel)
                }
                .padding(.horizontal, style.points(12))
                .frame(height: style.points(FixedLayoutRules.chatHeaderHeight))
                .background(ThemeTokens.hover.color)
                .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
            }
            PreviewChat(style: style)
        }
    }

    private struct Review: Identifiable {
        var id: String
        var title: String
        var lines: String
        var age: String
    }

    private static let reviews = [
        Review(
            id: "uploads #482", title: "Retry an upload that lost its connection",
            lines: "+124 -31", age: "12 min"),
        Review(
            id: "search #219", title: "Keep the index while it rebuilds", lines: "+310 -88",
            age: "1 h"),
        Review(id: "docs #58", title: "Say what a restart keeps", lines: "+9 -2", age: "1 d"),
    ]

    private var reviews: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.reviews) { review in
                VStack(alignment: .leading, spacing: style.points(1)) {
                    Text("\(Text(review.id).foregroundStyle(style.dim)) \(review.title)")
                        .lineLimit(1)
                    Text("\(review.lines)  \(review.age)")
                        .font(style.font(11)).foregroundStyle(style.dim)
                }
                .padding(.horizontal, style.points(12)).padding(.vertical, style.points(6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var usage: some View {
        VStack(alignment: .leading, spacing: style.points(9)) {
            limit("5-hour limit", 42)
            limit("7-day limit", 61)
        }
        .padding(.horizontal, style.points(12)).padding(.vertical, style.points(9))
    }

    private func limit(_ name: String, _ percent: Int) -> some View {
        VStack(spacing: style.points(5)) {
            HStack {
                Text(name)
                Spacer(minLength: 0)
                Text("\(percent)%").font(style.font(12, weight: .semibold))
            }
            PreviewBar(fraction: Double(percent) / 100, colour: Look.reviewed, style: style)
        }
    }

    private var status: some View {
        HStack(spacing: style.points(9)) {
            Look.passed.color.clipShape(Circle())
                .frame(width: style.points(7), height: style.points(7))
            Text("Claude Code")
        }
        .padding(style.points(12))
    }
}

private struct PreviewBar: View {
    let fraction: Double
    let colour: TokenColour
    let style: PanelStyle

    var body: some View {
        style.edge.frame(height: style.points(4))
            .overlay(alignment: .leading) {
                GeometryReader { room in
                    colour.color.frame(width: room.size.width * fraction)
                }
            }
    }
}

// What a session has done so far, as a terminal shows it.
private struct PreviewChat: View {
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("> Carry on with basket totals")
            step("Read(packages/checkout-api/src/orders.ts)", "Read 214 lines")
            step(
                "Update(packages/checkout-api/src/orders.ts)", "Added 18 lines, removed 7 lines")
            step("Bash(npm test -- orders)", "Tests  42 passed (42)")
            Text("\u{273b} Working\u{2026} (3m 12s)").foregroundStyle(Look.waiting.color)
                .padding(.top, style.points(11))
            Spacer(minLength: 0)
            Text(">").foregroundStyle(SoftLook.second.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: style.points(33))
                .overlay(alignment: .top) { line }
                .overlay(alignment: .bottom) { line }
        }
        .lineLimit(1)
        .font(Font(Fonts.look(.name, metrics: style.metrics) as CTFont))
        .foregroundStyle(SoftLook.text.color)
        .padding(style.points(14))
        .fitted()
    }

    private var line: some View {
        SoftLook.quietEdge.color.opacity(0.7).frame(height: style.points(1))
    }

    private func step(_ call: String, _ result: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: style.points(8)) {
                Look.passed.color.clipShape(Circle())
                    .frame(width: style.points(7), height: style.points(7))
                Text(call)
            }
            Text("\u{23bf}  \(result)").padding(.leading, style.points(16))
        }
        .padding(.top, style.points(11))
    }
}

extension View {
    // Has the room it gets and no more, however much there is in it.
    fileprivate func fitted() -> some View {
        frame(
            minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
            alignment: .topLeading
        )
        .clipped()
    }
}
