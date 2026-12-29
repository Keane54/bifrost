// Where the card of an Overview is (docs/behaviour/overview.md, "The card"): over all the frames of
// the canvas, under the row it's about, or above that one when there's no room under it, and never
// over it. With folder tabs it hangs from its tab. A press anywhere else closes it, and still does
// what it does there.
//
// It's like a menu: all of it is there in the frame after the click, and it's gone in one as well.
// Nothing in it slides or fades, also when it goes from one session to the next.
//
// With folder tabs the note about what was just done is here too, next to the strip, as there's no
// room for it in the Overview itself.
import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// What a card starts from, in the coordinates of its list, and how it hangs there.
package struct CardAnchor: Equatable, Sendable {
    package enum Side: Sendable {
        // Under a row, or over it.
        case row
        // From a folder tab along the top, or at the side.
        case topTab, sideTab
    }

    package var rect: CGRect
    package var side: Side
}

@MainActor
package final class OverviewCardLayer: NSView {
    private let model: OverviewModel
    private let look: PanelLook
    private let list: (PanelID) -> OverviewListView?
    private let place = CardPlace()
    private var host: PassiveHostingView<CardScreen>?
    private var sendBox: SendBoxView?
    private let note = PassiveHostingView(rootView: OverviewNote())
    private var following: [Task<Void, Never>] = []
    private var presses: Any?
    // The row of a card's list that was just clicked. Its card is another one by the time of the
    // second click of a double-click.
    private var justPicked: OverviewSpot?

    package init(
        model: OverviewModel, look: PanelLook, list: @escaping (PanelID) -> OverviewListView?
    ) {
        self.model = model
        self.look = look
        self.list = list
        super.init(frame: .zero)
        note.isHidden = true
        addSubview(note)
        let cards = Observations { model.card }
        let notes = Observations {
            NoteShown(
                text: model.overviewLook.style == .tabs ? model.noticeText : nil,
                hasUndo: model.noticeHasUndo, metrics: look.metrics)
        }
        following = [
            Task { [weak self] in for await card in cards { self?.show(card) } },
            Task { [weak self] in for await note in notes { self?.show(note) } },
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        for task in following { task.cancel() }
        watchPresses(false)
    }

    override package var isFlipped: Bool { true }

    // The rect of the card, or nil while there's none.
    package var card: CGRect? { place.card == nil ? nil : place.rect }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        let inside = convert(point, from: superview)
        let isOnNote = !note.isHidden && note.frame.contains(inside)
        return isOnNote || card?.contains(inside) == true ? super.hitTest(point) : nil
    }

    override package func layout() {
        super.layout()
        host?.frame = bounds
        placeNote()
    }

    // MARK: - What it shows

    // Somebody has just done something, which shows in the same frame.
    func update() { show(model.card) }

    private func show(_ card: OverviewCard?) {
        guard card != place.card else { return }
        guard let card else { return close() }
        makeHost()
        place.anchor = anchor(card)
        place.card = card
        watchPresses(true)
    }

    // It's gone, or what it was about is, so it doesn't come back by itself. The keyboard goes back
    // to the rows once somebody has closed it or sent their answer. When it went by itself they may
    // still be typing, and in the rows that would be commands.
    private func close() {
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        let hasSent = sendBox.map { $0.hasFocus && !$0.look.isWriting } ?? false
        let isTheirs = !model.isCardOpen || hasSent
        let panel = place.card?.panel
        place.card = nil
        watchPresses(false)
        model.closeCard()
        guard hadKeyboard, let panel else { return }
        if isTheirs { list(panel)?.focus() } else { (window as? BifrostWindow)?.rest() }
    }

    // The rows have moved.
    package func follow() {
        guard let card = place.card else { return }
        let anchor = anchor(card)
        if anchor != place.anchor { place.anchor = anchor }
    }

    private func anchor(_ card: OverviewCard) -> CardAnchor {
        guard let list = list(card.panel), list.window === window else { return place.anchor }
        var anchor = list.anchor(of: card)
        anchor.rect = convert(anchor.rect, from: list)
        return anchor
    }

    // MARK: - The note

    private struct NoteShown: Equatable {
        var text: String?
        var hasUndo: Bool
        var metrics: CanvasMetrics
    }

    private func show(_ shown: NoteShown) {
        note.isHidden = shown.text == nil
        note.rootView = OverviewNote(
            text: shown.text ?? "", metrics: shown.metrics,
            undo: shown.hasUndo ? { [weak model] in model?.undoMark() } : nil)
        placeNote()
    }

    // At the end of the strip of the Overview that was used last, and on the sessions' side of it.
    private func placeNote() {
        guard !note.isHidden, let panel = model.layout.layout.lastOverview,
            let list = list(panel), list.window === window
        else { return }
        let strip = convert(list.strip, from: list)
        let size = note.fittingSize
        let gap = look.metrics.points(12)
        let isTop = model.overviewLook.position == .top
        note.frame = NSRect(
            x: (isTop ? strip.maxX - gap : strip.minX - gap) - size.width,
            y: isTop ? strip.maxY + gap : strip.maxY - gap - size.height,
            width: size.width, height: size.height)
    }

    private func makeHost() {
        guard host == nil else { return }
        let item = model.selectedItem()?.model
        sendBox = item.map { item in
            SendBoxView(model: item.sendBox) { item.selection.selectedRow?.sessionId }
        }
        let host = PassiveHostingView(
            rootView: CardScreen(
                place: place, model: model, item: item, sendBox: sendBox, look: look,
                list: list))
        host.sizingOptions = []
        host.frame = bounds
        addSubview(host, positioned: .below, relativeTo: note)
        self.host = host
    }

    // MARK: - A press outside

    private func watchPresses(_ isOn: Bool) {
        if isOn, presses == nil {
            presses = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                self?.pressed(event) == true ? nil : event
            }
        } else if !isOn, let presses {
            NSEvent.removeMonitor(presses)
            self.presses = nil
        }
    }

    // The list does this itself for a press on it, as a second click on the same row only closes
    // the card. True for one that nobody else gets.
    package func pressed(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let shown = place.card,
            window.menuIsNotOpen
        else { return false }
        let picked = justPicked
        justPicked = nil
        // Wherever it is, as the card can be lower than the list was.
        if event.type == .leftMouseDown, event.clickCount == 2, let picked {
            model.open(picked)
            return true
        }
        let point = event.locationInWindow
        if card?.contains(convert(point, from: nil)) == true { return false }
        if let list = list(shown.panel), list.window === window,
            list.bounds.contains(list.convert(point, from: nil))
        {
            return false
        }
        model.closeCard()
        return false
    }

    // A row of the card's list was clicked, and its own card takes the place of the list.
    func picked(_ spot: OverviewSpot) { justPicked = spot }
}

extension NSWindow {
    // A press in a menu over the card isn't one outside it.
    fileprivate var menuIsNotOpen: Bool { (self as? BifrostWindow)?.menuIsOpen != true }
}

// The card, the row it belongs to and where it ended up, in the points of the layer.
@MainActor
@Observable
private final class CardPlace {
    var card: OverviewCard?
    var anchor = CardAnchor(rect: .zero, side: .row)
    @ObservationIgnored var rect = CGRect.zero
}

private struct CardScreen: View {
    let place: CardPlace
    let model: OverviewModel
    let item: SelectedItemModel?
    let sendBox: SendBoxView?
    let look: PanelLook
    let list: (PanelID) -> OverviewListView?

    var body: some View {
        let style = PanelStyle(
            metrics: look.metrics, transparency: look.panelTransparency, isSoft: true)
        CardLayout(anchor: place.anchor, metrics: look.metrics) {
            if let card = place.card {
                Group {
                    if let spot = card.spot {
                        OverviewCardView(
                            spot: spot, model: model, item: item, sendBox: sendBox, style: style)
                    } else if let target = card.list, let list = list(card.panel) {
                        OverviewListCard(
                            target: target, scene: list.tabsScene, model: model, list: list,
                            style: style
                        )
                        .id(target)
                    }
                }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(Self.space))
                } action: {
                    place.rect = $0
                }
            }
        }
        // The tabs slide when a session comes in, and an open list of them doesn't go along.
        .transaction { $0.animation = nil }
        .coordinateSpace(.named(Self.space))
    }

    private nonisolated static let space = "canvas"
}

// Under its row or its tab, or above it when there's no room, or beside a tab at the side. It's
// always whole inside the canvas, and scrolls when it would otherwise cover what it's about.
private struct CardLayout: Layout {
    let anchor: CardAnchor
    let metrics: CanvasMetrics

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(
        in area: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let edge = metrics.points(8)
        // One line of the card is over the edge of its tab, so the two are one thing.
        let gap = metrics.points(anchor.side == .row ? 3 : -1)
        let row = anchor.rect
        for card in subviews {
            let width = min(metrics.points(OverviewCardView.width), area.width - 2 * edge)
            func needed(in room: CGFloat?) -> CGFloat {
                card.sizeThatFits(ProposedViewSize(width: width, height: room)).height
            }
            var height = min(
                needed(in: nil), metrics.points(OverviewCardView.mostHeight),
                area.height - 2 * edge)
            var (x, y) = (row.minX, row.minY)
            let (left, right) = (row.minX - gap - width, row.maxX + gap)
            if anchor.side == .sideTab, left >= edge {
                x = left
            } else if anchor.side == .sideTab, right + width <= area.width - edge {
                x = right
            } else {
                let (over, under) = (row.minY - gap - edge, area.height - edge - row.maxY - gap)
                let isUnder = height <= under || height > over && under >= over
                // Its name and its buttons always show.
                height = min(height, max(isUnder ? under : over, needed(in: 0)))
                y = isUnder ? row.maxY + gap : row.minY - gap - height
            }
            card.place(
                at: CGPoint(
                    x: area.minX + max(edge, min(x, area.width - width - edge)),
                    y: area.minY + max(edge, min(y, area.height - height - edge))),
                proposal: ProposedViewSize(width: width, height: height))
        }
    }
}
