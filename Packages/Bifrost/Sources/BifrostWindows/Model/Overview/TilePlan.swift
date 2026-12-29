// How the room of an Overview is shared out between its tiles, for TileLayout.
import BifrostLayout

// How much each session says, and in how many columns.
struct TileForm: Sendable, Equatable {
    // From only a name to all of the text.
    var attention: Int
    var newResponse: Int
    var working: Int
    var attentionColumns = 1
    var otherColumns = 1
    // The height of a row with only a name.
    var row = 28.0
    var hidesAges = false

    static let all = TileForm(attention: 3, newResponse: 2, working: 1)
    static let allInColumns = TileForm(
        attention: 3, newResponse: 2, working: 1, attentionColumns: 2, otherColumns: 3)

    // From the most to the least. What needs attention keeps its text the longest.
    static let inOrder: [TileForm] = [
        (3, 2, 1), (3, 1, 1), (2, 1, 1), (2, 1, 0), (2, 0, 0), (1, 0, 0), (0, 0, 0),
    ].flatMap { attention, newResponse, working in
        let text = TileForm(attention: attention, newResponse: newResponse, working: working)
        var forms = [(1, 1, 28.0), (2, 1, 28), (2, 2, 27), (2, 4, 25)].map { form in
            var text = text
            (text.attentionColumns, text.otherColumns, text.row) = form
            return text
        }
        // Without its time, a narrow tile has room for the whole name.
        if newResponse == 0, working == 0, var last = forms.last {
            last.hidesAges = true
            forms.append(last)
        }
        return forms
    }

    private func level(of kind: TileKind) -> Int {
        switch kind {
        case .attention: attention
        case .newResponse: newResponse
        case .working: working
        case .pulls, .idle, .parked, .dismissed: 0
        }
    }

    // The same with the next higher level of text for the kind, or nil.
    func more(for kind: TileKind) -> TileForm? {
        var form = self
        switch kind {
        case .attention where attention < 3: form.attention += 1
        case .newResponse where newResponse < 2: form.newResponse += 1
        case .working where working < 1: form.working += 1
        default: return nil
        }
        return form
    }

    func columns(for kind: TileKind) -> Int {
        kind == .attention ? attentionColumns : otherColumns
    }

    func showsAge(in kind: TileKind) -> Bool { !hidesAges || kind == .attention }

    func showsChoices(of item: TileContent.Item, in kind: TileKind) -> Bool {
        kind == .attention && attention == 3 && item.text != nil && item.choices > 0
    }

    func lines(of item: TileContent.Item, in kind: TileKind, width: Double) -> Int {
        let most =
            switch kind {
            case .attention: [0, 1, 2, 9][attention]
            case .newResponse: [0, 1, 3][newResponse]
            default: level(of: kind)
            }
        guard most > 0, let text = item.text else { return 0 }
        return text.lines(in: max(60, width - TileLayout.Metrics.sides - 2), most: most)
    }

    func height(of item: TileContent.Item, in kind: TileKind, width: Double) -> Double {
        let lines = lines(of: item, in: kind, width: width)
        guard lines > 0 else { return row }
        let line = TileLayout.Metrics.line
        let choices = showsChoices(of: item, in: kind) ? Double(item.choices) * line + 2 : 0
        return row + 2 + Double(lines) * line + choices
    }

    // No name is cut off up to 26 characters, and a text needs some more to read well.
    func leastColumn(_ content: TileContent) -> Double {
        let longest = TileLayout.Metrics.longestName
        let name = content.items.map { min(longest, $0.nameWidth + 3) + $0.eyeWidth }.max() ?? 0
        let time: Double =
            content.kind == .pulls ? 24 : showsAge(in: content.kind) ? TileLayout.Metrics.age : 0
        let text: Double =
            switch content.kind {
            case .attention where attention > 0: 290
            case .newResponse where newResponse > 0: 265
            default: 0
            }
        return max(text, TileLayout.Metrics.sides + name + time)
    }

    // What the rows of a tile cover at the least, whatever its width turns out to be.
    func leastArea(_ content: TileContent, in width: Double) -> Double {
        let hasText = level(of: content.kind) > 0
        let heights = content.items.reduce(0) { sum, item in
            sum + row + (hasText && item.text != nil ? 2 + TileLayout.Metrics.line : 0)
        }
        return heights * min(width, leastColumn(content))
    }

    func leastTile(_ content: TileContent) -> Double {
        max(leastColumn(content) + 2, content.titleWidth + 42)
    }
}

// The rows of a tile from top to bottom in columns, as low as they get.
struct TileColumns: Sendable, Equatable {
    struct Place: Sendable, Equatable {
        var column: Int
        var y: Double
        var height: Double
    }

    var count = 1
    var height = 0.0
    var places: [Place] = []

    init(_ content: TileContent, width: Double, form: TileForm) {
        guard !content.items.isEmpty else { return }
        let most = min(
            form.columns(for: content.kind), content.items.count,
            Int(width / form.leastColumn(content)))
        var best: (count: Int, height: Double, heights: [Double])?
        for count in 1...max(1, most) {
            let heights = content.items.map {
                form.height(of: $0, in: content.kind, width: width / Double(count))
            }
            let height = Self.lowest(heights, columns: count)
            // One more column has to be worth it.
            if best.map({ height < $0.height - 10 }) ?? true { best = (count, height, heights) }
        }
        guard let best else { return }
        (count, height) = (best.count, best.height)
        var (column, y) = (0, 0.0)
        for item in best.heights {
            if y > 0, y + item > best.height { (column, y) = (column + 1, 0) }
            places.append(Place(column: column, y: y, height: item))
            y += item
        }
    }

    // The lowest height in whole units at which the rows fit in the columns in their order.
    private static func lowest(_ heights: [Double], columns: Int) -> Double {
        var high = heights.reduce(0, +)
        guard columns > 1 else { return high }
        var low = max(heights.max() ?? 0, (high / Double(columns)).rounded(.down))
        while low < high {
            let middle = ((low + high) / 2).rounded(.down)
            if fits(heights, columns: columns, height: middle) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return high
    }

    private static func fits(_ heights: [Double], columns: Int, height: Double) -> Bool {
        var (column, y) = (1, 0.0)
        for item in heights {
            if y > 0, y + item > height { (column, y) = (column + 1, 0) }
            y += item
        }
        return column <= columns
    }
}

struct TilePlan {
    struct Tile {
        var content: TileContent
        var width: Double
        var form: TileForm
        // The sessions there's no room for.
        var more = 0
        var columns: TileColumns

        init(_ content: TileContent, width: Double, form: TileForm, shown: Int = .max) {
            self.content = content
            self.content.items = Array(content.items.prefix(shown))
            self.width = width
            self.form = form
            more = shown == 0 ? 0 : content.items.count - self.content.items.count
            columns = TileColumns(self.content, width: width, form: form)
        }

        // With the line that says how many more there are.
        var height: Double { columns.height + (more > 0 ? form.row : 0) }
    }

    // Tiles beside each other, all as high as the highest one needs.
    struct Band {
        var tiles: [Tile]
        // Of the rows, and of what's around them.
        var height: Double
        var chrome: Double

        init(_ tiles: [Tile]) {
            self.tiles = tiles
            height = tiles.map(\.height).max() ?? 0
            chrome =
                height > 0
                ? TileLayout.Metrics.heading + TileLayout.Metrics.bottom : TileLayout.Metrics.title
        }
    }

    private(set) var bands: [Band] = []
    // The rows are a bit higher when there's room left.
    private(set) var stretch = 1.0

    private let contents: [TileContent]
    private let width: Double
    private let room: Double
    // How many sessions a tile shows when that isn't all of them.
    private var shown: [TileKind: Int] = [:]

    init(_ contents: [TileContent], in size: LayoutSize) {
        self.contents = contents
        width = max(1, size.w - 2 * TileLayout.Metrics.margin)
        room = size.h - 2 * TileLayout.Metrics.margin
        // Sharing out the widths is most of the work, so a form that couldn't fit in any way is
        // left out. The last one counts even so.
        var form = TileForm.all
        for next in TileForm.inOrder {
            form = next
            let area = contents.reduce(0) { $0 + next.leastArea($1, in: width) }
            guard area <= width * room || next == TileForm.inOrder.last else { continue }
            bands = bands(form)
            if height <= room { break }
        }
        while height > room, let (kind, count) = fewer() {
            shown[kind] = count
            bands = bands(form)
        }
        for index in bands.indices { useSpareRoom(in: index) }
        let around = bands.reduce(gaps) { $0 + $1.chrome }
        let rows = bands.reduce(0) { $0 + $1.height }
        if rows > 0 { stretch = max(1, min(1.28, (room - around) / rows)) }
    }

    private var gaps: Double { TileLayout.Metrics.gap * Double(max(0, bands.count - 1)) }
    private var height: Double { bands.reduce(gaps) { $0 + $1.height + $1.chrome } }

    // The tile that shows fewer sessions than now when nothing else makes it all fit: the one that
    // makes its band the highest, and what needs attention last. Below the least that's useful
    // the others become a heading, which still has their number.
    private func fewer() -> (TileKind, Int)? {
        let tiles = bands.flatMap(\.tiles)
        func highest(above least: (TileKind) -> Int) -> Tile? {
            let fitting = tiles.filter { $0.content.items.count > least($0.content.kind) }
            let others = fitting.filter { $0.content.kind != .attention }
            return (others.isEmpty ? fitting : others).max { $0.height < $1.height }
        }
        // "1 more" would take the room of the one it stands for. When it's far too high, each tile
        // gives its part at once.
        func less(_ tile: Tile, _ least: Int) -> (TileKind, Int) {
            let part = Int((height - room) / tile.form.row / Double(tiles.count))
            let count = tile.content.items.count - max(1, part) - (tile.more == 0 ? 1 : 0)
            return (tile.content.kind, max(least, count))
        }
        if let tile = highest(above: { $0 == .attention ? 3 : $0 == .pulls ? .max : 2 }) {
            return less(tile, tile.content.kind == .attention ? 3 : 2)
        }
        guard let tile = highest(above: { $0 == .attention ? 1 : 0 }) else { return nil }
        return tile.content.kind == .attention ? less(tile, 1) : (tile.content.kind, 0)
    }

    private func bands(_ form: TileForm) -> [Band] {
        TileKind.bands.flatMap { kinds in
            let tiles = kinds.compactMap { kind in contents.first { $0.kind == kind } }
            return tiles.isEmpty ? [] : bands(tiles, form)
        }
    }

    // One band, or more of them when the tiles don't all fit beside each other.
    private func bands(_ contents: [TileContent], _ form: TileForm) -> [Band] {
        let least = contents.map { min(width, form.leastTile($0)) }
        var used = 0.0
        let fitting = least.prefix { least in
            used += least + TileLayout.Metrics.gap
            return used - TileLayout.Metrics.gap <= width
        }.count
        guard fitting == contents.count else {
            return bands(Array(contents.prefix(fitting)), form)
                + bands(Array(contents.dropFirst(fitting)), form)
        }
        return [shareOut(contents, least: least, form)]
    }

    // The widths that make the band the lowest, and leave the least empty room beside the highest
    // tile. It tries them in steps of a 24th of the width. The last tile gets what's left.
    private func shareOut(_ contents: [TileContent], least: [Double], _ form: TileForm) -> Band {
        let free = width - TileLayout.Metrics.gap * Double(contents.count - 1)
        let step = free / 24
        let last = contents.count - 1
        let most = last == 0 ? 0 : Int((free - least.reduce(0, +) + 1) / step)
        // Each tile at each width it can have. For the last one that's by the steps that the
        // others have taken.
        let tiles = contents.enumerated().map { place, content in
            (0...max(0, most)).map { steps in
                let width =
                    place == last
                    ? free - least.dropLast().reduce(0, +) - Double(steps) * step
                    : least[place] + Double(steps) * step
                return Tile(content, width: width, form: form, shown: shown[content.kind] ?? .max)
            }
        }
        let sizes = tiles.map { $0.map { (height: $0.height, area: $0.height * $0.width) } }
        var best: (cost: Double, steps: [Int])?
        var steps = Array(repeating: 0, count: contents.count)
        // The height is the one of the highest tile so far, and the area is what the rows take up.
        func weigh(_ place: Int, used: Int, height: Double, area: Double) {
            if let best, height >= best.cost - 0.5 { return }
            guard place <= last else {
                let cost = height + (height - area / free) * 0.35
                if best.map({ cost < $0.cost - 0.5 }) ?? true { best = (cost, steps) }
                return
            }
            for step in place == last ? used...used : 0...max(0, most - used) {
                steps[place] = step
                let size = sizes[place][step]
                weigh(
                    place + 1, used: place == last ? used : used + step,
                    height: max(height, size.height), area: area + size.area)
            }
        }
        weigh(0, used: 0, height: 0, area: 0)
        return Band(zip(tiles, best?.steps ?? []).map { $0[$1] })
    }

    // A tile beside a higher one says more when that makes nothing higher.
    private mutating func useSpareRoom(in band: Int) {
        for index in bands[band].tiles.indices {
            var tile = bands[band].tiles[index]
            guard shown[tile.content.kind] == nil else { continue }
            var form = tile.form
            while let next = form.more(for: tile.content.kind) {
                form = next
                guard form.leastColumn(tile.content) <= tile.width else { continue }
                let fuller = Tile(tile.content, width: tile.width, form: form)
                if fuller.height <= bands[band].height + 1 { tile = fuller }
            }
            bands[band].tiles[index] = tile
        }
    }
}
