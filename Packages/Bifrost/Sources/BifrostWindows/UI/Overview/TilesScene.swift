// What the tiles of an Overview show now (docs/behaviour/overview.md, "The tiles"): the faces of
// the tiles and the rows, each at its place. TilesCanvas draws them, and OverviewListView has the
// pointer and the keyboard. The small Overview in Settings has a scene of its own.
//
// Each face keeps its identity while it's about the same thing, so a change in Movement slides it
// to its new place.
import AppKit
import BifrostLayout
import BifrostLook
import Observation

@MainActor
@Observable
package final class TilesScene {
    typealias Target = OverviewTarget

    struct TileFace: Identifiable, Equatable {
        struct ID: Hashable {
            var kind: TileKind
            // Goes up when another tile gets larger or smaller. This one makes way then, and comes
            // back where it belongs, so only the one that was pressed moves.
            var turn: Int
        }

        var id: ID
        var tile: TileLayout.Tile
        var count: Int
        // How much of its colour is in it.
        var tint = 0.0
        // How long it waits before it fades in.
        var wait = 0.0
    }

    struct RowFace: Identifiable, Equatable {
        var id: Target
        var row: TileLayout.Row
        // nil for "3 more".
        var line: OverviewLine?
        var wait = 0.0
    }

    struct ButtonFace: Equatable {
        var kind: TileKind
        var rect: LayoutRect

        var target: Target { .all(kind) }
    }

    private(set) var tiles: [TileFace] = []
    private(set) var rows: [RowFace] = []
    // The button for all in the large tile.
    private(set) var button: ButtonFace?
    // The rows of a large tile are cut off at its edge once they've arrived.
    private(set) var clip: LayoutRect?
    // How far it's scrolled, in layout units.
    private(set) var offset = 0.0
    var metrics = CanvasMetrics(interfaceScale: 100)
    var pointed: Target?
    var pressed: Target?
    var selected: OverviewSpot?
    // The selection is brighter while the keys act on it.
    var hasKeyboard = false

    @ObservationIgnored package private(set) var layout = TileLayout([], in: LayoutSize(w: 0, h: 0))
    @ObservationIgnored package private(set) var shown = OverviewTiles(rows: [])
    @ObservationIgnored private(set) var lines: [OverviewSpot: OverviewLine] = [:]
    @ObservationIgnored private var counts: [TileKind: Int] = [:]
    @ObservationIgnored private let measures = TileMeasures()
    @ObservationIgnored private var contents: [TileContent] = []
    @ObservationIgnored private(set) var size = LayoutSize(w: 0, h: 0)
    @ObservationIgnored private(set) var large: TileKind?
    @ObservationIgnored private var turns: [TileKind: Int] = [:]
    @ObservationIgnored private var clipping: Task<Void, Never>?
    // How often it was all laid out, for a test.
    @ObservationIgnored package private(set) var layouts = 0

    package init() {}

    isolated deinit { clipping?.cancel() }

    // MARK: - What it shows

    // The tiles with what each row says, in a size. The tiles are only laid out again when that
    // can change something. slides is false for a change nobody should see move.
    func show(
        _ tiles: OverviewTiles, lines: [OverviewSpot: OverviewLine], in size: LayoutSize,
        large: TileKind?, now: Int, slides: Bool = true
    ) {
        let contents = measures.measure { tiles.tiles.map { content($0, lines) } }
        let old = layout
        let isTurned = large != self.large
        var isMoved = false
        if contents != self.contents || size != self.size || isTurned {
            layouts += 1
            layout = TileLayout(contents, in: size, large: large)
            isMoved = layout != old
        }
        if isTurned {
            for kind in TileKind.allCases where kind != large && kind != self.large {
                turns[kind, default: 0] += 1
            }
        }
        let isSameSize = size == self.size
        (self.contents, self.size, self.large) = (contents, size, large)
        (shown, self.lines) = (tiles, lines)
        counts = Dictionary(uniqueKeysWithValues: tiles.tiles.map { ($0.kind, $0.count) })
        let slides = slides && isSameSize && !old.tiles.isEmpty && isMoved
        Movement.run(Movement.tile, slides: slides) {
            if isTurned { offset = 0 }
            draw(turned: isTurned, now: now)
        }
        if isMoved { clip(after: slides && isTurned) }
    }

    // While somebody's pointer is on the tiles everything stays, and only says something else.
    // The numbers in the headings are those of now.
    func say(_ lines: [OverviewSpot: OverviewLine], counts: [TileKind: Int]? = nil, now: Int) {
        self.lines = lines
        if let counts { self.counts = counts }
        Movement.run(0, slides: false) { draw(turned: false, now: now) }
    }

    private func draw(turned: Bool, now: Int) {
        let there = Set(tiles.map(\.id.kind))
        let tiles = layout.tiles.map { tile in
            TileFace(
                id: .init(kind: tile.kind, turn: turns[tile.kind] ?? 0), tile: tile,
                count: counts[tile.kind] ?? 0, tint: tint(tile.kind, now: now),
                wait: turned && there.contains(tile.kind) ? 0.11 : 0.13)
        }
        let known = Set(rows.map(\.id))
        var arrivals = 0
        let rows = rowsInView.map { row in
            let target = Self.target(row)
            var face = RowFace(id: target, row: row)
            if case .spot(let spot) = target { face.line = lines[spot] }
            if !known.contains(target) {
                // One after the other, as far as anybody can tell.
                face.wait = 0.19 + Double(min(arrivals, 10)) * 0.014
                arrivals += 1
            }
            return face
        }
        if tiles != self.tiles { self.tiles = tiles }
        if rows != self.rows { self.rows = rows }
        let button = layout.button.flatMap { rect in
            layout.scroll?.kind.map { ButtonFace(kind: $0, rect: rect) }
        }
        if button != self.button { self.button = button }
    }

    static func target(_ row: TileLayout.Row) -> Target {
        switch row.content {
        case .spot(let spot): .spot(spot)
        case .more: .more(row.kind)
        }
    }

    // Needs attention gets yellower with the longest wait in it: a step at 2, 5, 15, 30 and 60
    // minutes.
    private func tint(_ kind: TileKind, now: Int) -> Double {
        guard kind == .attention else { return kind == .newResponse ? 0.09 : 0 }
        let since = (shown[kind]?.spots ?? []).compactMap { lines[$0]?.since }.min() ?? now
        let steps = [2, 5, 15, 30, 60].prefix { now - since >= $0 * 60_000 }.count
        return 0.084 + Double(steps) * 0.018
    }

    private func content(_ tile: OverviewTiles.Tile, _ lines: [OverviewSpot: OverviewLine])
        -> TileContent
    {
        let kind = tile.kind
        let title = measures.width(Self.title(kind, tile.count), .semibold)
        let items = tile.spots.map { spot in
            let line = lines[spot]
            var item = TileContent.Item(
                spot,
                nameWidth: measures.width(
                    line?.name ?? "", kind == .attention ? .semibold : .regular),
                eyeWidth: line?.watch == nil ? 0 : TileRowView.eye + TileRowView.eyeGap)
            if let line, !line.text.isEmpty {
                switch kind {
                case .attention, .newResponse:
                    item.text = measures.text(line.text, line.isCode ? .code : .prose)
                case .working: item.text = .oneLine
                case .pulls, .idle, .parked, .dismissed: break
                }
            }
            if kind == .attention { item.choices = line?.choices.count ?? 0 }
            return item
        }
        return TileContent(kind, titleWidth: title, items: items)
    }

    static func title(_ kind: TileKind, _ count: Int) -> String { "\(kind.title) (\(count))" }

    // MARK: - Scrolling

    func scroll(to offset: Double) {
        guard offset != self.offset else { return }
        Movement.run(0, slides: false) {
            self.offset = offset
            let rows = rowsInView
            if rows.map(Self.target) != self.rows.map(\.id) {
                self.rows = rows.map { row in
                    let target = Self.target(row)
                    var line: OverviewLine?
                    if case .spot(let spot) = target { line = lines[spot] }
                    return RowFace(id: target, row: row, line: line)
                }
            }
        }
    }

    // The rows that are scrolled away aren't drawn.
    private var rowsInView: [TileLayout.Row] {
        guard let scroll = layout.scroll else { return layout.rows }
        return layout.rows.filter { row in
            row.rect.y - offset < scroll.rect.y + scroll.rect.h
                && row.rect.y + row.rect.h - offset > scroll.rect.y
        }
    }

    private func clip(after isLate: Bool) {
        clipping?.cancel()
        let rect = layout.scroll.flatMap { $0.kind == nil ? nil : $0.rect }
        guard isLate, !Movement.isOff, rect != nil else {
            clip = rect
            return
        }
        clip = nil
        clipping = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Movement.tile + 0.08))
            guard !Task.isCancelled else { return }
            self?.clip = rect
        }
    }

    // MARK: - What's where

    // What's at a point, in layout units.
    package func target(at point: LayoutPoint) -> OverviewTarget? {
        let isScrolling = layout.scroll.map { $0.kind == nil || $0.rect.contains(point) } ?? false
        var moved = point
        if isScrolling { moved.y += offset }
        if let button, button.rect.contains(moved), isScrolling { return button.target }
        if isScrolling || layout.scroll?.kind == nil,
            let row = layout.rows.first(where: { $0.rect.contains(moved) })
        {
            return Self.target(row)
        }
        let place = layout.scroll?.kind == nil ? moved : point
        guard let tile = layout.tiles.first(where: { $0.rect.contains(place) }) else { return nil }
        let isHeading = place.y < tile.rect.y + TileLayout.Metrics.title
        return isHeading ? .heading(tile.kind) : nil
    }

    // Where a row shows now, or nil when it's in no tile or scrolled away.
    package func rect(of spot: OverviewSpot) -> LayoutRect? {
        guard var rect = layout.row(spot)?.rect else { return nil }
        rect.y -= layout.scroll == nil ? 0 : offset
        return rect
    }
}

extension LayoutRect {
    fileprivate func contains(_ point: LayoutPoint) -> Bool { Geometry.contains(self, point) }
}
