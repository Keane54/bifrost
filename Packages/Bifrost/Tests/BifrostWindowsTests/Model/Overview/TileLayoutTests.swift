import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// What has to be true of the tiles whatever is in them and however large the panel is, and what
// they do with more or less room (docs/behaviour/overview.md, "The tiles").
@Suite("Tile layout")
struct TileLayoutTests {
    // The width of a letter of a name, in Geist Mono at 12 units.
    private static let letter = 7.08

    // MARK: - The rules, for many sessions and sizes

    private static let crowds: [[TileKind: Int]] = [
        [.working: 1], [.attention: 1, .idle: 40], [.pulls: 2, .dismissed: 3],
        [.attention: 4, .newResponse: 3, .working: 5, .pulls: 2, .idle: 2, .parked: 1],
        [.attention: 7, .newResponse: 9, .working: 15, .pulls: 2, .idle: 9],
        [.attention: 30], [.newResponse: 60, .parked: 1],
        [
            .attention: 20, .newResponse: 35, .working: 45, .pulls: 2, .idle: 30, .parked: 12,
            .dismissed: 8,
        ],
    ]
    private static let sizes = [200.0, 290, 360, 428, 638, 858, 1400].flatMap { width in
        [90.0, 200, 330, 500, 740, 1100].map { LayoutSize(w: width, h: $0) }
    }

    @Test(arguments: crowds)
    func everythingHasAPlaceOfItsOwn(_ crowd: [TileKind: Int]) {
        var random = SeededRandom(seed: 23)
        let contents = Self.contents(crowd, &random)
        for size in Self.sizes {
            for large in [nil] + contents.map({ Optional($0.kind) }) {
                let layout = TileLayout(contents, in: size, large: large)
                Self.expectRoom(layout, in: size, "\(size), \(String(describing: large))")
                if large == nil { Self.expectAll(contents, in: layout, "\(size)") }
            }
        }
    }

    // Nothing is outside of the panel or of what scrolls in it, and nothing lies over another.
    private static func expectRoom(_ layout: TileLayout, in size: LayoutSize, _ about: String) {
        let whole = LayoutRect(
            x: 0, y: 0, w: size.w,
            h: layout.scroll.flatMap { $0.kind == nil ? $0.contentHeight : nil } ?? size.h)
        for tile in layout.tiles {
            #expect(whole.contains(tile.rect), "\(tile.kind) is outside: \(about)")
        }
        #expect(!hasOverlap(layout.tiles.map(\.rect)), "tiles overlap: \(about)")
        #expect(!hasOverlap(layout.rows.map(\.rect)), "rows overlap: \(about)")
        for row in layout.rows {
            var room = layout.tiles.first { $0.kind == row.kind }?.rect
            if let scroll = layout.scroll, scroll.kind == row.kind {
                room = scroll.rect
                room?.h = scroll.contentHeight
            }
            #expect(room?.contains(row.rect) == true, "\(row.content) is outside: \(about)")
            #expect(row.rect.h >= 18, "\(row.content) is too low: \(about)")
        }
    }

    // Every tile is there in its place. A session is a row, or it's in the number of the last row,
    // or in the one of the heading when that's all there's room for.
    private static func expectAll(
        _ contents: [TileContent], in layout: TileLayout, _ about: String
    ) {
        expectEqual(layout.tiles.map(\.kind), contents.map(\.kind))
        for (one, next) in zip(layout.tiles, layout.tiles.dropFirst()) {
            #expect(
                next.rect.y > one.rect.y || (next.rect.y == one.rect.y && next.rect.x > one.rect.x),
                "\(next.kind) isn't after \(one.kind): \(about)")
        }
        for content in contents {
            let rows = layout.rows.filter { $0.kind == content.kind }
            guard !rows.isEmpty else { continue }
            let shown = rows.compactMap(\.spot)
            expectEqual(shown, content.items.prefix(shown.count).map(\.spot))
            expectEqual(shown.count + rows.reduce(0) { $0 + $1.more }, content.items.count)
        }
    }

    // Only a panel that's narrower than such a name with its sign and its time can't keep to it.
    @Test(arguments: crowds)
    func aNameOf26LettersIsNeverCutOff(_ crowd: [TileKind: Int]) {
        var random = SeededRandom(seed: 5)
        let contents = Self.contents(crowd, &random)
        let widths = Dictionary(
            uniqueKeysWithValues: contents.flatMap(\.items).map { ($0.spot, $0.nameWidth) })
        for size in Self.sizes where size.w >= 18 + 187 + 47 + 53 {
            for row in TileLayout(contents, in: size).rows {
                guard let spot = row.spot, let name = widths[spot] else { continue }
                let time = row.kind == .pulls ? 24.0 : row.hasAge ? 53 : 0
                #expect(
                    row.rect.w + 1 >= min(name, 26 * Self.letter) + 47 + time,
                    "\(spot) is cut off at \(size)")
            }
        }
    }

    // MARK: - More room and less

    private static let usual: [TileKind: Int] = [
        .attention: 3, .newResponse: 3, .working: 4, .pulls: 2, .idle: 2, .parked: 1,
    ]

    private static func usual(_ width: Double, _ height: Double) -> TileLayout {
        var random = SeededRandom(seed: 1)
        return TileLayout(contents(usual, &random), in: LayoutSize(w: width, h: height))
    }

    // From all of the text to only the names, and what needs attention keeps its text the longest.
    @Test func lessRoomTakesTheTextAway() {
        func lines(_ kind: TileKind, _ layout: TileLayout) -> Int {
            layout.rows.filter { $0.kind == kind }.reduce(0) { $0 + $1.lines }
        }
        let layouts = stride(from: 1100.0, through: 260, by: -40).map { Self.usual(638, $0) }
        #expect(layouts[0].rows.contains { $0.kind == .attention && $0.hasChoices })
        #expect(lines(.working, layouts[0]) == 4)
        for layout in layouts where lines(.newResponse, layout) > 0 {
            #expect(lines(.attention, layout) > 0)
        }
        let withoutResponses = layouts.first { lines(.newResponse, $0) == 0 }
        #expect(withoutResponses.map { lines(.attention, $0) > 0 } == true)
        #expect(layouts.last.map { lines(.attention, $0) == 0 } == true)
    }

    // A wide panel has two tiles beside each other, and a narrow one has them under each other.
    @Test func aNarrowPanelHasItsTilesUnderEachOther() {
        func rect(_ kind: TileKind, _ layout: TileLayout) -> LayoutRect? {
            layout.tiles.first { $0.kind == kind }?.rect
        }
        let (wide, narrow) = (Self.usual(858, 740), Self.usual(360, 1100))
        expectEqual(rect(.newResponse, wide)?.y, rect(.working, wide)?.y)
        expectEqual(rect(.newResponse, narrow)?.x, rect(.working, narrow)?.x)
        expectEqual(rect(.attention, wide)?.w, 858 - 16)
    }

    // The rows only get a little higher, so a few sessions don't end up far from each other.
    @Test func roomToSpareStaysEmpty() {
        var random = SeededRandom(seed: 1)
        let few = Self.contents([.working: 2, .idle: 1], &random)
        let layout = TileLayout(few, in: LayoutSize(w: 638, h: 740))
        #expect(layout.tiles.allSatisfy { $0.rect.y + $0.rect.h < 300 })
        #expect(TileLayout([], in: LayoutSize(w: 638, h: 740)).tiles.isEmpty)
    }

    // What a working session does changes all the time, and that alone moves nothing.
    @Test func whatASessionWorksOnMovesNothing() {
        let item = TileContent.Item(.row("a"), nameWidth: 80, text: .oneLine)
        let layout = TileLayout(
            [TileContent(.working, titleWidth: 80, items: [item])], in: LayoutSize(w: 300, h: 300))
        expectEqual(layout.rows.map(\.lines), [1])
    }

    // MARK: - A large tile

    @Test func aLargeTileHasAllOfItsTextOverTheHeadingsOfTheOthers() {
        var random = SeededRandom(seed: 9)
        let contents = Self.contents(Self.crowds[4], &random)
        let layout = TileLayout(contents, in: LayoutSize(w: 638, h: 740), large: .newResponse)
        let large = layout.tiles.first { $0.isLarge }
        expectEqual(large?.kind, .newResponse)
        // One of them has nothing to say.
        #expect(layout.rows.allSatisfy { $0.kind == .newResponse && $0.more == 0 })
        expectEqual(layout.rows.count, 9)
        expectEqual(layout.rows.count { $0.lines > 0 }, 8)
        for tile in layout.tiles where !tile.isLarge {
            expectEqual(tile.rect.h, 30)
            #expect(tile.rect.y > (large?.rect.y ?? 0) + (large?.rect.h ?? 0))
        }
        // All of them can be read at once from there, and what needs attention can't.
        #expect(layout.button != nil)
        #expect(
            TileLayout(contents, in: LayoutSize(w: 638, h: 740), large: .attention).button == nil)
    }

    // The last session of a category can go while its tile is large.
    @Test func aLargeTileThatIsntThereChangesNothing() {
        var random = SeededRandom(seed: 9)
        let contents = Self.contents([.working: 3, .idle: 4], &random)
        let size = LayoutSize(w: 638, h: 740)
        expectEqual(
            TileLayout(contents, in: size, large: .attention), TileLayout(contents, in: size))
    }

    // MARK: - The words of a text

    @Test func aTextTakesItsLinesWordByWord() {
        let text = TileText(words: [40, 40, 40], space: 5)
        expectEqual(text.lines(in: 200, most: 9), 1)
        expectEqual(text.lines(in: 90, most: 9), 2)
        expectEqual(text.lines(in: 50, most: 9), 3)
        expectEqual(text.lines(in: 50, most: 2), 2)
        // A path that's longer than a line goes on in the next one.
        expectEqual(TileText(words: [250], space: 5).lines(in: 100, most: 9), 3)
    }

    // MARK: - Invented sessions

    private static func contents(_ crowd: [TileKind: Int], _ random: inout SeededRandom)
        -> [TileContent]
    {
        TileKind.allCases.compactMap { kind in
            guard let count = crowd[kind] else { return nil }
            let items = (0..<count).map { item(kind, $0, &random) }
            return TileContent(
                kind, titleWidth: Double(kind.title.count + 5) * letter, items: items)
        }
    }

    private static func item(_ kind: TileKind, _ number: Int, _ random: inout SeededRandom)
        -> TileContent.Item
    {
        func text(_ count: ClosedRange<Int>) -> TileText {
            let words = (0..<Int.random(in: count, using: &random)).map { _ in
                Double.random(in: 8...70, using: &random)
            }
            return TileText(words: words, space: 3.7)
        }
        var item = TileContent.Item(
            .row("\(kind.rawValue)-\(number)"),
            nameWidth: Double(Int.random(in: 4...40, using: &random)) * letter)
        switch kind {
        case .attention:
            item.text = text(1...40)
            item.choices = Int.random(in: 0...4, using: &random)
        case .newResponse: item.text = number % 7 == 6 ? nil : text(1...60)
        case .working: item.text = .oneLine
        case .pulls, .idle, .parked, .dismissed: break
        }
        return item
    }

    private static func hasOverlap(_ rects: [LayoutRect]) -> Bool {
        rects.enumerated().contains { place, one in
            rects[(place + 1)...].contains { other in
                one.x < other.x + other.w && other.x < one.x + one.w && one.y < other.y + other.h
                    && other.y < one.y + one.h
            }
        }
    }
}

extension TileLayout.Row {
    fileprivate var spot: OverviewSpot? {
        if case .spot(let spot) = content { spot } else { nil }
    }

    fileprivate var more: Int {
        if case .more(let count) = content { count } else { 0 }
    }
}

extension LayoutRect {
    // Up to a rounded edge.
    fileprivate func contains(_ other: LayoutRect) -> Bool {
        other.x >= x - 1 && other.y >= y - 1 && other.x + other.w <= x + w + 1
            && other.y + other.h <= y + h + 1
    }
}

// The same numbers in each run (SplitMix64).
private struct SeededRandom: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var mixed = seed
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
