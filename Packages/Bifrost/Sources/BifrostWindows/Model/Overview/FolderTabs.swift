// Where the folder tabs of an Overview go, as plain values (docs/behaviour/overview.md, "Folder
// tabs"). What needs attention has a tab each at the one end, and every other category has one with
// its number at the other. Everything is in layout units from the top left of the panel's content.
import BifrostLayout
import BifrostLook

package struct FolderTabs: Sendable, Equatable {
    // What a tab needs to have room for. Whoever draws the tabs measures the widths.
    package struct Label: Sendable, Equatable {
        package var target: OverviewTarget
        package var nameWidth: Double
        // The number behind the name, or 0 without one.
        package var countWidth: Double

        package init(_ target: OverviewTarget, nameWidth: Double, countWidth: Double = 0) {
            self.target = target
            // Whole units, as a tab that's rounded to less would cut its name off.
            self.nameWidth = nameWidth.rounded(.up)
            self.countWidth = countWidth.rounded(.up)
        }
    }

    package struct Tab: Sendable, Equatable {
        package var target: OverviewTarget
        package var rect: LayoutRect
        package var hasName: Bool
    }

    package enum Metrics {
        package static let gap = 3.0
        // Before the first and after the last one.
        static let end = 8.0
        static let top = (y: 4.0, height: 28.0)
        static let side = (standard: 206.0, compact: 34.0)
        static let sideHeight = (standard: 30.0, compact: 32.0, compactCount: 40.0)
        // The least a session gets along the top with its name.
        static let named = 147.0
        // Around the name along the top: the edges, the padding, the sign and what's between them.
        static let aroundName = 47.0
        static let aroundSign = 33.0
        static let more = 33.0
    }

    // Along the top or the right edge.
    package private(set) var strip = LayoutRect(x: 0, y: 0, w: 0, h: 0)
    // From the first end to the other.
    package private(set) var tabs: [Tab] = []
    // How many sessions that need attention are behind the tab with their number.
    package private(set) var hidden = 0

    // urgent is in the order they came, so a new one is always last and pushes nothing aside.
    package init(
        urgent: [Label], others: [Label], in size: LayoutSize, look: OverviewLook, moreWidth: Double
    ) {
        let isTop = look.position == .top
        let depth = min(look.list.depth, isTop ? size.h : size.w)
        strip =
            isTop
            ? LayoutRect(x: 0, y: 0, w: size.w, h: depth)
            : LayoutRect(x: size.w - depth, y: 0, w: depth, h: size.h)
        let along = max(0, (isTop ? size.w : size.h) - 2 * Metrics.end)
        let gap = Metrics.gap
        var hasNames = look.size == .standard
        var last = others.map { Self.length(of: $0, isTop: isTop, hasName: hasNames) }
        func room() -> Double {
            let taken = last.reduce(0) { $0 + $1 + gap }
            return along - taken - (last.isEmpty || urgent.isEmpty ? 0 : Metrics.end) + gap
        }
        let least = Self.least(isTop: isTop, size: look.size)
        // The names of the others go before a session has to.
        if isTop, hasNames, room() < (urgent.isEmpty ? 0 : least + gap) {
            hasNames = false
            last = others.map { Self.length(of: $0, isTop: isTop, hasName: false) }
        }
        let places = max(0, Int((room() / (least + gap)).rounded(.down)))
        let shown = urgent.count > places ? max(0, places - 1) : urgent.count
        hidden = urgent.count - shown

        var first = urgent.prefix(shown).map { _ in least }
        let more = isTop && look.size == .standard ? moreWidth : Metrics.more
        if isTop, look.size == .standard, shown > 0 {
            let left = room() - gap - (hidden > 0 ? more + gap : 0) - Double(shown - 1) * gap
            first = SessionTabs.widths(
                urgent.prefix(shown).map { $0.nameWidth + Metrics.aroundName }, in: left,
                most: .infinity)
        }
        var targets = urgent.prefix(shown).map(\.target)
        if hidden > 0 {
            targets.append(.more(.attention))
            first.append(isTop ? more : Self.least(isTop: false, size: look.size))
        }
        place(
            targets, first, others.map(\.target), last, along: along, isTop: isTop,
            hasNames: (first: look.size == .standard, last: hasNames))
    }

    package subscript(_ target: OverviewTarget) -> Tab? { tabs.first { $0.target == target } }

    // The first ones from the one end, and the last ones up to the other. In a panel too small for
    // all of them each gives up the same share.
    private mutating func place(
        _ targets: [OverviewTarget], _ first: [Double], _ others: [OverviewTarget],
        _ last: [Double], along: Double, isTop: Bool, hasNames: (first: Bool, last: Bool)
    ) {
        let gap = Metrics.gap
        let whole = (first + last).reduce(-gap) { $0 + $1 + gap }
        let share = whole > along ? along / whole : 1
        func add(_ target: OverviewTarget, at start: Double, _ length: Double, _ hasName: Bool) {
            let from = (Metrics.end + start).rounded()
            let to = (Metrics.end + start + length).rounded()
            let rect =
                isTop
                ? LayoutRect(x: from, y: Metrics.top.y, w: to - from, h: Metrics.top.height)
                : LayoutRect(x: strip.x + sideInset, y: from, w: strip.w - sideInset, h: to - from)
            tabs.append(Tab(target: target, rect: rect, hasName: hasName))
        }
        var start = 0.0
        for (target, length) in zip(targets, first) {
            add(target, at: start, length * share, hasNames.first)
            start += (length + gap) * share
        }
        start = along - last.reduce(-gap) { $0 + $1 + gap } * share
        for (target, length) in zip(others, last) {
            add(target, at: start, length * share, hasNames.last)
            start += (length + gap) * share
        }
    }

    // Between the sessions and the tabs at the side.
    private var sideInset: Double { min(4, strip.w) }

    private static func least(isTop: Bool, size: TabsSize) -> Double {
        switch (isTop, size) {
        case (true, .standard): Metrics.named
        case (true, .compact): Metrics.aroundSign
        case (false, .standard): Metrics.sideHeight.standard
        case (false, .compact): Metrics.sideHeight.compact
        }
    }

    private static func length(of label: Label, isTop: Bool, hasName: Bool) -> Double {
        switch (isTop, hasName) {
        case (true, true):
            label.nameWidth + Metrics.aroundName
                + (label.countWidth > 0 ? label.countWidth + 8 : 0)
        case (true, false):
            Metrics.aroundSign + (label.countWidth > 0 ? label.countWidth + 5 : 0)
        case (false, true): Metrics.sideHeight.standard
        case (false, false):
            label.countWidth > 0 ? Metrics.sideHeight.compactCount : Metrics.sideHeight.compact
        }
    }
}

extension OverviewList {
    // How much of the panel a strip takes.
    fileprivate var depth: Double {
        switch self {
        case .tiles: 0
        case .top(let depth), .side(let depth): depth
        }
    }
}
