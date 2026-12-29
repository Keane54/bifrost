// Where the tiles of an Overview go and how much each session says there, as plain values
// (docs/behaviour/overview.md, "The tiles"). One calculation decides it for the whole panel. It
// goes from all of the text down to a name and a time each, and takes the first that fits.
//
// Everything is in layout units from the top left of the panel's content, so the scale of the
// interface changes nothing here.
import BifrostLayout

// What a tile has, as far as its size depends on it. Whoever draws the tiles measures the widths.
package struct TileContent: Sendable, Equatable {
    package struct Item: Sendable, Equatable {
        package var spot: OverviewSpot
        package var nameWidth: Double
        // What the eye of a watched session takes after its name.
        package var eyeWidth: Double
        package var text: TileText?
        // How many answers its question offers, a line each.
        package var choices: Int

        package init(
            _ spot: OverviewSpot, nameWidth: Double, eyeWidth: Double = 0, text: TileText? = nil,
            choices: Int = 0
        ) {
            self.spot = spot
            self.nameWidth = nameWidth
            self.eyeWidth = eyeWidth
            self.text = text
            self.choices = choices
        }
    }

    package var kind: TileKind
    package var titleWidth: Double
    // From top to bottom, and never empty.
    package var items: [Item]

    package init(_ kind: TileKind, titleWidth: Double, items: [Item]) {
        self.kind = kind
        self.titleWidth = titleWidth
        self.items = items
    }
}

// The widths of the words of a text, to know how many lines it takes.
package struct TileText: Sendable, Equatable {
    package var words: [Double]
    package var space: Double

    package init(words: [Double], space: Double) {
        self.words = words
        self.space = space
    }

    // Whatever it says, it's one line, so its tile stays as it is while the text changes.
    package static let oneLine = TileText(words: [0], space: 0)

    // The lines it takes, or most when it takes more than those. A word that's too long for a
    // line goes on in the next one.
    func lines(in width: Double, most: Int) -> Int {
        var lines = 1
        var x = 0.0
        for word in words {
            if x > 0, x + space + word > width {
                lines += 1
                x = 0
            }
            x += (x > 0 ? space : 0) + word
            while x > width, lines < most {
                lines += 1
                x -= width
            }
            if lines >= most { return most }
        }
        return lines
    }
}

package struct TileLayout: Sendable, Equatable {
    package struct Tile: Sendable, Equatable {
        package var kind: TileKind
        package var rect: LayoutRect
        // The one the user made large.
        package var isLarge = false
    }

    package struct Row: Sendable, Equatable {
        package enum Content: Sendable, Hashable {
            case spot(OverviewSpot)
            // The ones there's no room for, by their number.
            case more(Int)
        }

        package var kind: TileKind
        package var content: Content
        package var rect: LayoutRect
        // The most lines of its text, and 0 for a row with only a name.
        package var lines = 0
        package var hasChoices = false
        package var hasProject = false
        package var hasContext = false
        package var hasAge = true
    }

    // The part that scrolls: the sessions of the large tile, or all of it in a panel that hasn't
    // even room for the headings.
    package struct Scroll: Sendable, Equatable {
        package var kind: TileKind?
        package var rect: LayoutRect
        package var contentHeight: Double
    }

    // In their fixed order, without the ones that have nothing.
    package private(set) var tiles: [Tile] = []
    package private(set) var rows: [Row] = []
    package private(set) var scroll: Scroll?
    // The button above the sessions of a large tile, for all of them at once.
    package private(set) var button: LayoutRect?

    package init(_ contents: [TileContent], in size: LayoutSize, large: TileKind? = nil) {
        guard !contents.isEmpty else { return }
        if let large = contents.first(where: { $0.kind == large }) {
            place(large, over: contents.filter { $0.kind != large.kind }, in: size)
        } else {
            place(TilePlan(contents, in: size), in: size)
        }
    }

    package func row(_ spot: OverviewSpot) -> Row? {
        rows.first { $0.content == .spot(spot) }
    }

    // The row beside one, for the arrow keys: the nearest that way, and rather one at the same
    // height than one that's closer. nil when there's none.
    package func spot(beside spot: OverviewSpot, isRight: Bool) -> OverviewSpot? {
        guard let from = row(spot)?.rect else { return nil }
        return rows.compactMap { row -> (spot: OverviewSpot, far: Double)? in
            guard case .spot(let spot) = row.content else { return nil }
            let across =
                isRight ? row.rect.x - (from.x + from.w) : from.x - (row.rect.x + row.rect.w)
            guard across > -2 else { return nil }
            let down = abs(row.rect.y - from.y)
            return (spot, across + 3 * down)
        }.min { $0.far < $1.far }?.spot
    }

    // MARK: - All of them

    private mutating func place(_ plan: TilePlan, in size: LayoutSize) {
        var y = Metrics.margin
        for band in plan.bands {
            var x = Metrics.margin
            let height = band.height * plan.stretch + band.chrome
            for tile in band.tiles {
                tiles.append(
                    Tile(kind: tile.content.kind, rect: .edges(x, y, x + tile.width, y + height)))
                place(tile, at: (x + 1, y + Metrics.heading), stretch: plan.stretch)
                x += tile.width + Metrics.gap
            }
            y += height + Metrics.gap
        }
        let height = y - Metrics.gap + Metrics.margin
        if height > size.h + 1 {
            scroll = Scroll(
                rect: LayoutRect(x: 0, y: 0, w: size.w, h: size.h), contentHeight: height)
        }
    }

    private mutating func place(
        _ tile: TilePlan.Tile, at corner: (x: Double, y: Double), stretch: Double
    ) {
        let columns = tile.columns
        let width = (tile.width - 2) / Double(columns.count)
        for (item, place) in zip(tile.content.items, columns.places) {
            let x = corner.x + Double(place.column) * width
            let y = corner.y + place.y * stretch
            let lines = tile.form.lines(of: item, in: tile.content.kind, width: width)
            rows.append(
                Row(
                    kind: tile.content.kind, content: .spot(item.spot),
                    rect: .edges(x, y, x + width, y + place.height * stretch - 1), lines: lines,
                    hasChoices: tile.form.showsChoices(of: item, in: tile.content.kind),
                    hasProject: width > Metrics.projectWidth,
                    hasContext: width > item.nameWidth + item.eyeWidth + Metrics.contextWidth,
                    hasAge: tile.form.showsAge(in: tile.content.kind)))
        }
        guard tile.more > 0 else { return }
        let y = corner.y + columns.height * stretch
        rows.append(
            Row(
                kind: tile.content.kind, content: .more(tile.more),
                rect: .edges(
                    corner.x, y, corner.x + tile.width - 2, y + tile.form.row * stretch - 1)))
    }

    // MARK: - One large tile

    // It has all of its text and the others are a heading each under it, all as high as they are
    // when the panel has nothing else. In a panel without room for those it's alone.
    private mutating func place(
        _ content: TileContent, over others: [TileContent], in size: LayoutSize
    ) {
        let width = size.w - 2 * Metrics.margin
        let perRow = max(1, min(others.count, Int(width / Metrics.titleWidth)))
        let headings = Double((others.count + perRow - 1) / perRow) * (Metrics.title + Metrics.gap)
        let room = size.h - 2 * Metrics.margin
        let isAlone = room - headings < Metrics.leastLarge
        let most = isAlone ? room : room - headings

        let button = content.kind.hasButtonForAll ? Metrics.button + Metrics.gap : 0
        let chrome = Metrics.heading + Metrics.bottom + 4
        var tile = TilePlan.Tile(content, width: width, form: .all)
        if tile.columns.height + button + chrome > most {
            tile = TilePlan.Tile(content, width: width, form: .allInColumns)
        }
        let height = min(most, tile.columns.height + button + chrome)
        let left = Metrics.margin
        tiles.append(
            Tile(
                kind: content.kind, rect: .edges(left, left, left + width, left + height),
                isLarge: true))
        let top = left + Metrics.heading
        if button > 0 {
            self.button = .edges(left + 12, top, left + width - 12, top + Metrics.button)
        }
        place(tile, at: (left + 1, top + button), stretch: 1)
        scroll = Scroll(
            kind: content.kind, rect: .edges(left + 1, top, left + width - 1, left + height - 2),
            contentHeight: tile.columns.height + button)

        guard !isAlone else { return }
        for (place, other) in others.enumerated() {
            let (line, column) = place.quotientAndRemainder(dividingBy: perRow)
            let count = Double(min(perRow, others.count - line * perRow))
            let wide = (width - Metrics.gap * (count - 1)) / count
            let x = left + Double(column) * (wide + Metrics.gap)
            let y = left + height + Metrics.gap + Double(line) * (Metrics.title + Metrics.gap)
            tiles.append(Tile(kind: other.kind, rect: .edges(x, y, x + wide, y + Metrics.title)))
        }
    }

    enum Metrics {
        // Around the tiles, and between them.
        static let margin = 8.0
        static let gap = 6.0
        // A heading with the line under it, the room under the last row, and a heading alone.
        static let heading = 31.0
        static let bottom = 7.0
        static let title = 30.0
        // The least width of a heading that's alone.
        static let titleWidth = 178.0
        static let line = 18.0
        static let button = 26.0
        static let leastLarge = 100.0
        // What a row has beside its name: the sign and the padding, and the time.
        static let sides = 47.0
        static let age = 53.0
        // A name of 26 characters, the longest that's never cut off.
        static let longestName = 187.0
        // From this width a row has its project too, or beside its name the context.
        static let projectWidth = 330.0
        static let contextWidth = 145.0
    }
}

extension LayoutRect {
    // Between whole units, so what's next to each other never overlaps and has no soft edges.
    fileprivate static func edges(_ x: Double, _ y: Double, _ right: Double, _ bottom: Double)
        -> LayoutRect
    {
        LayoutRect(
            x: x.rounded(), y: y.rounded(), w: right.rounded() - x.rounded(),
            h: bottom.rounded() - y.rounded())
    }
}
