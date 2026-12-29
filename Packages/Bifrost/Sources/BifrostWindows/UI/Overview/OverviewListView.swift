// The list of all sessions in an Overview, as tiles or as folder tabs, with the pointer and the
// keyboard (docs/behaviour/overview.md). What's drawn is TilesCanvas or TabsCanvas, in one SwiftUI
// host, and this view knows from their scenes what's where.
//
// - Nothing moves while the pointer is over it or its card is open. The rows and the tabs keep
//   their places and only say something else, until the pointer leaves, somebody does something
//   (OverviewModel.settled) or they press a key anywhere (letGo).
// - This view takes the keyboard at a click. It has the Overview rows mark, so the Bifrost keys act
//   on its rows. A key that none of them took comes to keyDown.
// - One TimerSlot changes the ages, and rests while nobody can see the panel (Sight).
// - An empty scroll view over the large tile has the scroll bar and the feel of a scroll.
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// What the list of one Overview shows.
package struct OverviewInput: Equatable, Sendable {
    package var tiles: OverviewTiles
    package var rows: [String: SessionRow]
    package var starting: [StartingSession]
    package var pulls: PullsWaiting?
    package var arePullsDismissed: Bool
    // True until the session list has loaded.
    package var listStarts: Bool
    package var spot: OverviewSpot?
    package var hasCard: Bool
    // The folder tab whose card shows.
    package var openTab: OverviewTarget?
    package var problem: OverviewProblem?
    package var settled: Int
    package var look: OverviewLook
    package var metrics: CanvasMetrics

    @MainActor
    package init(model: OverviewModel, panel: PanelID, look: PanelLook) {
        let card = model.card.flatMap { $0.panel == panel ? $0 : nil }
        tiles = model.tiles
        rows = Dictionary(model.sessions.rows.map { ($0.sessionId, $0) }) { first, _ in first }
        starting = model.starting()
        pulls = model.pulls
        arePullsDismissed = model.arePullsDismissed
        listStarts = model.sessions.status == .starting
        spot = model.selectedSpot
        hasCard = card != nil
        openTab = card?.list
        problem = model.problem
        settled = model.settled
        self.look = model.overviewLook
        metrics = look.metrics
    }

    func line(_ spot: OverviewSpot, now: Int) -> OverviewLine? {
        OverviewLine(
            spot, row: { rows[$0] }, starting: starting, pulls: pulls,
            arePullsDismissed: arePullsDismissed, now: now)
    }
}

// What the tiles and the folder tabs have in common for the pointer and the keyboard.
@MainActor
protocol OverviewScene: AnyObject {
    var metrics: CanvasMetrics { get set }
    var size: LayoutSize { get }
    var pointed: OverviewTarget? { get set }
    var pressed: OverviewTarget? { get set }
    var selected: OverviewSpot? { get set }
    var hasKeyboard: Bool { get set }
    var shown: OverviewTiles { get }
    var lines: [OverviewSpot: OverviewLine] { get }
    func target(at point: LayoutPoint) -> OverviewTarget?
}

extension TilesScene: OverviewScene {}
extension TabsScene: OverviewScene {}

// Either of the two, as chosen in Settings. One fades into the other.
private struct OverviewCanvas: View {
    let tiles: TilesScene
    let tabs: TabsScene
    var press: (OverviewTarget) -> Void = { _ in }
    var menu: (OverviewSpot) -> Void = { _ in }

    var body: some View {
        if tabs.isShown {
            TabsCanvas(scene: tabs, press: press, menu: menu)
        } else {
            TilesCanvas(scene: tiles, press: press, menu: menu)
        }
    }
}

@MainActor
package final class OverviewListView: NSView {
    package let panel: PanelID
    package let tilesScene = TilesScene()
    package let tabsScene = TabsScene()
    private let model: OverviewModel
    private let look: PanelLook
    // The key filter of the window, for the hold keys of a row click (D8).
    private let filter: () -> WindowKeyFilter?
    private let host: PassiveHostingView<OverviewCanvas>
    package let scrollView = NSScrollView()
    package let empty: PassiveHostingView<OverviewEmpty>
    package private(set) var input: OverviewInput?
    // The tile that somebody made large.
    package private(set) var large: TileKind?
    // Somebody moved the rows, for whoever shows something at one. When something that came in
    // moved them it isn't called, so an open card stays where it is.
    package var onMove: () -> Void = {}
    // Somebody clicked a session in the card of a tab.
    var onPickInList: (OverviewSpot) -> Void = { _ in }
    // The pointer in the coordinates of the window while it's over the list.
    private var pointer: NSPoint?
    // Somebody pressed a key since the pointer last moved here and since the card opened, so they
    // aren't about to click a row.
    private var hasLetGo = false
    // The rows stay where they are, so they can be older than input.
    private var isHeld = false
    // Runs while a click can become a double-click, which has to end on the row it began on.
    private let secondClick: TimerSlot
    package static let secondClickTime = Duration.milliseconds(200)
    private let ageTimer: TimerSlot
    private lazy var sight = Sight(of: self) { [weak self] seen in
        if seen { self?.ageTick() } else { self?.ageTimer.stop() }
    }
    private var hoverArea: NSTrackingArea?
    // The press on a session, which can become a drag.
    private var press: SessionPress?

    package init(
        panel: PanelID, model: OverviewModel, look: PanelLook,
        filter: @escaping () -> WindowKeyFilter?
    ) {
        self.panel = panel
        self.model = model
        self.look = look
        self.filter = filter
        ageTimer = TimerSlot(clock: model.clock)
        secondClick = TimerSlot(clock: model.clock)
        empty = PassiveHostingView(rootView: OverviewEmpty(model: model, look: look))
        host = PassiveHostingView(rootView: OverviewCanvas(tiles: tilesScene, tabs: tabsScene))
        super.init(frame: .zero)
        identifier = FocusMark.overviewRows(panel)
        host.sizingOptions = []
        host.rootView = OverviewCanvas(
            tiles: tilesScene, tabs: tabsScene, press: { [weak self] in self?.pick($0) },
            menu: { [weak self] in self?.showMenu($0) })
        addSubview(host)
        scrollView.documentView = ScrolledTiles()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.isHidden = true
        addSubview(scrollView)
        empty.isHidden = true
        addSubview(empty)
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        center.addObserver(
            self, selector: #selector(windowLeft), name: NSWindow.didResignKeyNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    // MARK: - The view

    override package func layout() {
        super.layout()
        host.frame = bounds
        if input != nil { update(isReleased: false, slides: false) }
    }

    // The panel is in no window.
    package func stop() {
        ageTimer.stop()
        scene?.pressed = nil
        hover(at: nil)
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

    // MARK: - What it shows

    package func apply(_ new: OverviewInput) {
        guard new != input else { return }
        let old = input
        input = new
        let hadCard = old.map { ($0.hasCard, $0.spot, $0.openTab) } ?? (false, nil, nil)
        if new.hasCard, hadCard != (true, new.spot, new.openTab) { hasLetGo = false }
        update(
            isReleased: old?.settled != new.settled || old?.look != new.look,
            slides: old?.metrics == new.metrics)
        // Only a selection that moved scrolls. What arrives never does.
        if new.spot != old?.spot, let spot = new.spot { reveal(spot) }
    }

    // Somebody has just done something, so it shows what's there now without waiting for the panel.
    func refresh() {
        guard window != nil, input != nil else { return }
        apply(OverviewInput(model: model, panel: panel, look: look))
    }

    // Tiles into tabs and back.
    private static let switching = 0.2
    private var hasTabs: Bool { input?.look.style == .tabs }
    // What draws the list now, or nil before it has anything to show.
    private var scene: (any OverviewScene)? {
        guard input != nil else { return nil }
        return hasTabs ? tabsScene as any OverviewScene : tilesScene
    }

    // The pointer is on a part of the list that somebody can see and click. Under another panel, a
    // card or a dialog it isn't, and between the folder tabs it's on the frame behind them.
    private var isUnderPointer: Bool {
        guard let pointer, let content = window?.contentView, let around = content.superview,
            let hit = content.hitTest(around.convert(pointer, from: nil))
        else { return false }
        return hit.isDescendant(of: self) || isDescendant(of: hit)
    }

    // The rows stay for a click that somebody may be about to do. In a window that isn't in front
    // or that has a menu open, the first click does something else.
    private var staysStill: Bool {
        guard let window, window.isKeyWindow, !hasLetGo else { return false }
        if input?.hasCard == true { return true }
        return (window as? BifrostWindow)?.menuIsOpen != true && isUnderPointer
    }

    // Somebody pressed a key, here or anywhere else in the window.
    func letGo() {
        hasLetGo = true
        if isHeld { update(isReleased: false) }
    }

    // Somebody's in the middle of a click, or it can still become a double-click.
    var isClicking: Bool { scene?.pressed != nil || secondClick.isRunning }

    // Show what's there now, unless the rows stay still. Then only what needs attention comes in,
    // so that nobody misses it, and one that left the session list stays as it was last.
    private func update(isReleased: Bool, slides: Bool = true) {
        guard let input, let scene else { return }
        isHeld = !isReleased && staysStill && !scene.shown.tiles.isEmpty
        let tiles =
            if !isHeld {
                input.tiles
            } else if isClicking {
                scene.shown
            } else {
                scene.shown.taking(attentionOf: input.tiles)
            }
        let isSame = isHeld && tiles == scene.shown
        let now = model.nowMilliseconds
        let lines = lines(of: tiles, now: now)
        let unit = input.metrics.points(1)
        let size = LayoutSize(w: Double(bounds.width / unit), h: Double(bounds.height / unit))
        let isTheirs = isReleased || size != scene.size
        scene.metrics = input.metrics
        scene.selected = input.spot
        if hasTabs != tabsScene.isShown {
            Movement.run(Self.switching, slides: sight.isSeen) { tabsScene.isShown = hasTabs }
        }
        if hasTabs {
            large = nil
        } else if large.map({ tiles[$0] == nil }) ?? false {
            large = nil
        }
        let counts = Dictionary(
            uniqueKeysWithValues: input.tiles.tiles.map { ($0.kind, $0.count) })
        if hasTabs {
            if isSame, size == tabsScene.size, input.look == tabsScene.look {
                tabsScene.say(lines, counts: counts, problem: input.problem)
            } else {
                tabsScene.show(
                    tiles, lines: lines, problem: input.problem, in: size, look: input.look,
                    slides: slides && sight.isSeen)
            }
            // After it, as the tab of what's selected can be another one now.
            let ofSelected = input.hasCard ? input.spot.flatMap(tabsScene.tab(of:)) : nil
            let open = input.openTab ?? ofSelected
            if open != tabsScene.open { tabsScene.open = open }
            scrollView.isHidden = true
        } else if isSame, size == tilesScene.size, large == tilesScene.large {
            tilesScene.say(lines, counts: counts, now: now)
        } else {
            tilesScene.show(
                tiles, lines: lines, in: size, large: large, now: now,
                slides: slides && sight.isSeen)
            placeScroll()
        }
        placeEmpty(isShown: tiles.tiles.isEmpty)
        scene.pointed = pointedTarget
        scheduleAge()
        if isTheirs { onMove() }
    }

    // Beside the strip, and where the tiles would be. An Overview with sessions in it has no room
    // for it next to the tabs, and nobody who has those needs to be told how to start one.
    private func placeEmpty(isShown: Bool) {
        var area = bounds
        if hasTabs {
            if tabsScene.look.position == .top {
                area.origin.y = strip.maxY
                area.size.height -= strip.maxY
            } else {
                area.size.width = strip.minX
            }
        }
        empty.frame = area
        empty.isHidden = !isShown || area.isEmpty
    }

    private func lines(of tiles: OverviewTiles, now: Int) -> [OverviewSpot: OverviewLine] {
        var lines: [OverviewSpot: OverviewLine] = [:]
        for spot in tiles.tiles.flatMap(\.spots) {
            lines[spot] = input?.line(spot, now: now) ?? scene?.lines[spot]
        }
        return lines
    }

    // One tile gets all of the room, or gives it back.
    package func toggleLarge(_ kind: TileKind) { setLarge(large == kind ? nil : kind) }

    private func setLarge(_ kind: TileKind?) {
        guard kind != large else { return }
        large = kind
        update(isReleased: true)
    }

    // What the keys select shows, also when it was one of the "3 more".
    private func reveal(_ spot: OverviewSpot) {
        // Behind a tab it has only its card to show, and a tab on its own says little more.
        if hasTabs {
            if hasKeyboard, model.card == nil { model.showCard(in: panel) }
            return
        }
        let scene = tilesScene
        if scene.layout.row(spot) == nil, hasKeyboard || input?.hasCard == true,
            let kind = scene.shown.kind(of: spot)
        {
            setLarge(kind)
        }
        guard let row = scene.layout.row(spot)?.rect, let scroll = scene.layout.scroll else {
            return
        }
        let top = scroll.kind == nil ? 0 : scroll.rect.y
        let (first, last) = (row.y - top, row.y + row.h - top)
        if first < scene.offset {
            self.scroll(to: first)
        } else if last > scene.offset + scroll.rect.h {
            self.scroll(to: last - scroll.rect.h)
        }
    }

    // MARK: - Scrolling

    private func placeScroll() {
        let scene = tilesScene
        guard let scroll = scene.layout.scroll else {
            scrollView.isHidden = true
            return
        }
        scrollView.isHidden = false
        scrollView.frame = scene.metrics.points(scroll.rect)
        scrollView.documentView?.frame = NSRect(
            x: 0, y: 0, width: scrollView.frame.width,
            height: scene.metrics.points(scroll.contentHeight))
        // Another tile starts at its top.
        self.scroll(to: scene.offset)
    }

    private func scroll(to offset: Double) {
        let clip = scrollView.contentView
        let target = clip.constrainBoundsRect(
            NSRect(
                origin: NSPoint(x: 0, y: tilesScene.metrics.points(offset)), size: clip.bounds.size)
        ).origin
        guard target != clip.bounds.origin else { return }
        clip.scroll(to: target)
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        guard !scrollView.isHidden else { return }
        let scene = tilesScene
        scene.scroll(to: Double(scrollView.contentView.bounds.minY / scene.metrics.points(1)))
        scene.pointed = pointedTarget
        onMove()
    }

    override package func scrollWheel(with event: NSEvent) {
        if scrollView.isHidden {
            super.scrollWheel(with: event)
        } else {
            scrollView.scrollWheel(with: event)
        }
    }

    // MARK: - The ages

    private func scheduleAge() {
        let now = model.nowMilliseconds
        let steps = (scene?.lines ?? [:]).values.compactMap(\.since)
            .map { OverviewFormat.ageStep($0, now: now) }
        guard sight.isSeen, let step = steps.min() else { return ageTimer.stop() }
        ageTimer.start(after: step) { [weak self] in self?.ageTick() }
    }

    private func ageTick() {
        guard let scene else { return }
        let now = model.nowMilliseconds
        let lines = lines(of: scene.shown, now: now)
        if hasTabs {
            tabsScene.say(lines, counts: nil, problem: input?.problem)
        } else {
            tilesScene.say(lines, counts: nil, now: now)
        }
        scheduleAge()
    }

    // MARK: - The keyboard

    override package var acceptsFirstResponder: Bool { true }
    // The rows are not in the Tab loop of the window. A click or the focus key focuses them.
    override package var canBecomeKeyView: Bool { false }

    override package func becomeFirstResponder() -> Bool {
        for scene in scenes { scene.hasKeyboard = true }
        return super.becomeFirstResponder()
    }

    override package func resignFirstResponder() -> Bool {
        for scene in scenes { scene.hasKeyboard = false }
        return super.resignFirstResponder()
    }

    private var scenes: [any OverviewScene] { [tilesScene, tabsScene] }
    private var hasKeyboard: Bool { window?.firstResponder === self }

    package func focus() {
        // The keyboard leaves the session inside that had it.
        model.layout.apply(.focusList(panel))
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    override package func keyDown(with event: NSEvent) {
        guard let key = KeyEvent(event, isComposing: false), let move = TilesMove(key),
            take(move)
        else { return super.keyDown(with: event) }
    }

    // False when there's nothing for the key to do, so Esc goes on and opens Settings.
    private func take(_ move: TilesMove) -> Bool {
        let page = tilesScene.layout.scroll.map { $0.rect.h - 31 } ?? 0
        switch move {
        case .close:
            if model.card != nil { model.closeCard() } else if large != nil { setLarge(nil) } else {
                return false
            }
        case .card:
            if model.card == nil { model.showCard(in: panel) } else { model.closeCard() }
        case .left, .right:
            let spot = model.selectedSpot
            let next = spot.flatMap { neighbour(of: $0, isRight: move == .right) }
            if let next {
                model.select(next)
            } else if spot.flatMap({ model.tiles.kind(of: $0) }) == nil,
                let first = model.tiles.spots.first
            {
                model.select(first)
            }
        case .pageUp: scroll(to: tilesScene.offset - page)
        case .pageDown: scroll(to: tilesScene.offset + page)
        case .top: scroll(to: 0)
        case .bottom: scroll(to: tilesScene.layout.scroll?.contentHeight ?? 0)
        }
        return true
    }

    // The next one in the row of tabs, or the nearest in the tile beside it.
    private func neighbour(of spot: OverviewSpot, isRight: Bool) -> OverviewSpot? {
        guard hasTabs else { return tilesScene.layout.spot(beside: spot, isRight: isRight) }
        let spots = TileKind.tabs.flatMap { model.tiles[$0]?.spots ?? [] }
        guard let place = spots.firstIndex(of: spot) else { return nil }
        let next = place + (isRight ? 1 : -1)
        return spots.indices.contains(next) ? spots[next] : nil
    }

    // Cmd+Z in the Edit menu.
    @objc package func undo(_ sender: Any?) { model.undoMark() }

    // MARK: - The pointer

    // Every press comes here, but for one on the scroll bar.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSScroller || hit.isDescendant(of: empty) { return hit }
        guard hasTabs else { return self }
        // Between the tabs is the frame, which moves the panel.
        let inside = convert(point, from: superview)
        let isOnStrip = strip.contains(inside)
        return isOnStrip && target(at: inside) == nil ? nil : self
    }

    private func target(under windowPoint: NSPoint?) -> OverviewTarget? {
        windowPoint.flatMap { target(at: convert($0, from: nil)) }
    }

    private func target(at point: NSPoint) -> OverviewTarget? {
        guard let scene else { return nil }
        let unit = scene.metrics.points(1)
        return scene.target(at: LayoutPoint(x: point.x / unit, y: point.y / unit))
    }

    private var pointedTarget: OverviewTarget? {
        isUnderPointer ? target(under: pointer) : nil
    }

    // The pointer moved over the tiles, or left them.
    func hover(at windowPoint: NSPoint?) {
        pointer = windowPoint
        let target = pointedTarget
        if target != scene?.pointed { scene?.pointed = target }
        if isHeld, !staysStill { update(isReleased: false) }
    }

    // Somebody went to another app or window, and may have left the pointer here.
    @objc private func windowLeft(_ notification: Notification) {
        if notification.object as? NSWindow === window { hover(at: nil) }
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override package func mouseMoved(with event: NSEvent) {
        hasLetGo = false
        hover(at: event.locationInWindow)
    }
    override package func mouseEntered(with event: NSEvent) { hover(at: event.locationInWindow) }
    override package func mouseExited(with event: NSEvent) { hover(at: nil) }

    // A press on a session claims a held hold key for it (D8). A Control-click is a right-click.
    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        hasLetGo = false
        focus()
        let target = target(under: event.locationInWindow)
        scene?.pressed = target
        if case .spot(let spot) = target { press = startPress(event, on: spot) }
        if target == nil { model.closeCard() }
    }

    // A press on a session, here or in the card of a tab.
    func startPress(_ event: NSEvent, on spot: OverviewSpot) -> SessionPress? {
        guard case .row(let id) = spot else { return nil }
        filter()?.rowPress(id)
        return SessionPress(event, on: model.chat(of: input?.rows[id]))
    }

    var canvas: CanvasView? { model.canvas }

    // Out of the tiles it becomes a tab, goes beside one or gets a panel of its own.
    override package func mouseDragged(with event: NSEvent) {
        if press?.move(event, on: canvas) == true { scene?.pressed = nil }
    }

    // On what the press was on it's a click.
    override package func mouseUp(with event: NSEvent) {
        let pressed = scene?.pressed
        scene?.pressed = nil
        let isDrag = press?.end(on: canvas) ?? false
        press = nil
        guard !isDrag, let pressed, target(under: event.locationInWindow) == pressed else {
            // What came in during the press.
            if isHeld { update(isReleased: false) }
            return
        }
        if case .spot = pressed, event.clickCount == 1 {
            secondClick.start(after: Self.secondClickTime) { [weak self] in
                if let self, isHeld { update(isReleased: false) }
            }
        }
        pick(pressed, clicks: event.clickCount)
    }

    // A click shows the card of a session, or closes it again, and a double-click opens the
    // session.
    func pick(_ target: OverviewTarget, clicks: Int = 1) {
        switch target {
        case .heading where hasTabs, .more where hasTabs, .problem: toggleList(target)
        case .heading(let kind):
            model.closeCard()
            toggleLarge(kind)
        case .more(let kind):
            model.closeCard()
            setLarge(kind)
        case .all(.pulls): model.mark(.pulls(.review))
        case .all(let kind): model.markAllRead(scene?.shown[kind]?.spots ?? [])
        case .spot(.start): break
        case .spot(let spot):
            let hadCard = model.card?.spot == spot
            if model.card?.list != nil { onPickInList(spot) }
            if case .row(let id) = spot {
                guard model.rowClicked(id, clicks: clicks, filter: filter()) else { return }
            } else {
                model.select(spot)
                if clicks == 2 { model.open(spot) }
            }
            guard clicks == 1 else { return }
            if hadCard { model.closeCard() } else { model.showCard(in: panel) }
        }
    }

    // The card with everything behind a folder tab. The same tab closes it again.
    private func toggleList(_ target: OverviewTarget) {
        if model.card?.list == target || tabsScene.open == target {
            model.closeCard()
        } else {
            model.showList(target, in: panel)
        }
    }

    // The row menu at the pointer. It doesn't change the selection (D6).
    override package func rightMouseDown(with event: NSEvent) {
        focus()
        guard case .spot(let spot) = target(under: event.locationInWindow) else { return }
        model.closeCard()
        showMenu(spot, at: convert(event.locationInWindow, from: nil), in: self)
    }

    func showMenu(_ spot: OverviewSpot, at point: NSPoint, in view: NSView) {
        if let row = spot.session.flatMap({ input?.rows[$0] }) {
            model.showRowMenu(row, point, view)
        }
    }

    // The same from VoiceOver, at the left of the bottom of the row.
    private func showMenu(_ spot: OverviewSpot) {
        if let rect = rect(of: spot) {
            showMenu(spot, at: NSPoint(x: rect.minX, y: rect.maxY), in: self)
        }
    }

    // Where a session is in this view: its row, or the tab it's behind.
    package func rect(of spot: OverviewSpot) -> NSRect? {
        guard hasTabs else { return tilesScene.rect(of: spot).map(tilesScene.metrics.points) }
        return tabsScene.tab(of: spot).flatMap(rect(of:))
    }

    private func rect(of tab: OverviewTarget) -> NSRect? {
        tabsScene.rect(of: tab).map(tabsScene.metrics.points)
    }

    // Where the strip of folder tabs is.
    var strip: NSRect { tabsScene.metrics.points(tabsScene.strip) }

    // What a card starts from, and where from there it goes.
    package func anchor(of card: OverviewCard) -> CardAnchor {
        let rect =
            switch card.subject {
            case .spot(let spot): rect(of: spot)
            case .list(let target): rect(of: target)
            }
        guard hasTabs else {
            // Behind "3 more" it has no row, so it starts at the top of the tiles.
            return CardAnchor(
                rect: rect ?? NSRect(x: 20, y: 40, width: 0, height: 0), side: .row)
        }
        return CardAnchor(
            rect: rect ?? tabsScene.metrics.points(tabsScene.strip),
            side: tabsScene.look.position == .top ? .topTab : .sideTab)
    }
}

extension OverviewListView: NSMenuItemValidation {
    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(undo(_:)) || model.canUndo
    }
}

// A key that no Bifrost key took. One with Command, Control or Option does nothing.
package enum TilesMove: Equatable {
    case left, right, card, close, pageUp, pageDown, top, bottom

    package init?(_ key: KeyEvent) {
        guard key.isDown, key.modifiers.isDisjoint(with: [.command, .control, .option]),
            case .named(let name) = key.key
        else { return nil }
        switch name {
        case .arrowLeft: self = .left
        case .arrowRight: self = .right
        case .space: self = .card
        case .escape: self = .close
        case .pageUp: self = .pageUp
        case .pageDown: self = .pageDown
        case .home: self = .top
        case .end: self = .bottom
        default: return nil
        }
    }
}

// As high as everything in the large tile. It draws nothing itself.
private final class ScrolledTiles: NSView {
    override var isFlipped: Bool { true }
}
