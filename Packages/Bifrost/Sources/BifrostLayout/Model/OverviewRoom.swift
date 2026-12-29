// How the panel of an Overview is shared out between its list and the sessions in it, inside its
// border and in layout units from the top left corner of its frame (docs/behaviour/windows.md,
// "Sessions in the Overview").

// What the Overview lists all sessions with: the tiles, or folder tabs in a strip along the top or
// the right side, which is this high or wide.
public enum OverviewList: Sendable, Equatable {
    case tiles, top(Double), side(Double)
}

package struct OverviewRoom: Sendable, Equatable {
    static let border = 1.0
    // Below this width inside the border the tiles are above the sessions.
    package static let sideBySide = 680.0
    static let tilesWidth = (usual: 640.0, least: 360.0, rest: 300.0)
    static let tilesHeight = (usual: 0.48, least: 220.0, rest: 200.0)

    package struct Pane: Sendable, Equatable {
        package var panel: PanelID
        package var rect: LayoutRect
    }

    // What moves the frame, and where another frame is dropped to stack the two: the title bar, or
    // the strip when that's all there is. The title bar is only as wide as the tiles, so the tabs
    // of the sessions are level with it.
    package private(set) var titleBar: LayoutRect
    package private(set) var hasTitleBar: Bool
    // The list with its title bar, or the strip. With no session open it's all there is.
    package private(set) var list: LayoutRect
    private let kindOfList: OverviewList
    // The list without its title bar.
    package var listBody: LayoutRect {
        kindOfList == .tiles ? list.split(top: Geometry.titleHeight).1 : list
    }
    // The tab in front with the tabs above it, then the sessions beside it.
    package private(set) var panes: [Pane] = []
    // True when the panes are below each other.
    package private(set) var isStacked = false
    // True with the tiles above the sessions.
    package private(set) var tilesAreAbove = false
    // The line between the tiles and the sessions, which somebody can drag. It has no thickness.
    package private(set) var line: LayoutRect?

    package init(
        _ size: LayoutSize, list kind: OverviewList, sessions: OverviewSessions, isStack: Bool
    ) {
        kindOfList = kind
        let bar = Geometry.titleHeight
        let whole = LayoutRect(
            x: Self.border, y: Self.border, w: max(0, size.w - 2 * Self.border),
            h: max(0, size.h - 2 * Self.border))
        var rest = whole
        // Folder tabs need no title. In a stack of panels there's one all the same, for its tabs.
        var under = whole
        if isStack, kind != .tiles { (_, under) = whole.split(top: bar) }
        switch kind {
        case .tiles where sessions.tabs.isEmpty:
            list = whole
        case .tiles where whole.w < Self.sideBySide:
            tilesAreAbove = true
            (list, rest) = whole.split(top: Self.tilesHeight(sessions.tiles.height, in: whole.h))
            line = LayoutRect(x: whole.x, y: rest.y, w: whole.w, h: 0)
        case .tiles:
            let width = Self.tilesWidth(sessions.tiles.width, in: whole.w)
            (rest, list) = whole.split(left: whole.w - width)
            line = LayoutRect(x: list.x, y: whole.y, w: 0, h: whole.h)
        case .top(let height):
            (list, rest) = under.split(top: height)
        case .side(let width):
            (rest, list) = under.split(left: max(0, whole.w - width))
        }
        hasTitleBar = kind == .tiles || isStack
        titleBar =
            kind == .tiles ? list.split(top: bar).0 : isStack ? whole.split(top: bar).0 : list
        guard !sessions.tabs.isEmpty else {
            if kind != .tiles { list = under }
            return
        }
        isStacked = rest.w <= rest.h * 1.35
        let shown = sessions.shown
        for (place, panel) in shown.enumerated() {
            let from = Double(place) / Double(shown.count)
            let to = Double(place + 1) / Double(shown.count)
            var rect = rest
            if isStacked {
                rect.y = rest.y + (rest.h * from).rounded()
                rect.h = rest.y + (rest.h * to).rounded() - rect.y
            } else {
                rect.x = rest.x + (rest.w * from).rounded()
                rect.w = rest.x + (rest.w * to).rounded() - rect.x
            }
            panes.append(Pane(panel: panel, rect: rect))
        }
    }

    // The sizes the tiles can have. What's left is enough for a session, and in a panel too small
    // for both each has half of it.
    package static func tilesWidth(_ wanted: Double?, in width: Double) -> Double {
        let most = max(width / 2, width - tilesWidth.rest)
        return min(most, max(tilesWidth.least, wanted ?? tilesWidth.usual)).rounded()
    }

    package static func tilesHeight(_ wanted: Double?, in height: Double) -> Double {
        let most = max(height / 2, height - tilesHeight.rest)
        return min(most, max(tilesHeight.least, wanted ?? height * tilesHeight.usual)).rounded()
    }

    // The tabs of the sessions.
    package var tabs: LayoutRect? { panes.first?.rect.split(top: Geometry.titleHeight).0 }
}

extension LayoutRect {
    // A rect inside a frame, on the canvas.
    func moved(by frame: LayoutRect) -> LayoutRect {
        LayoutRect(x: frame.x + x, y: frame.y + y, w: w, h: h)
    }

    fileprivate func split(top height: Double) -> (LayoutRect, LayoutRect) {
        let height = min(h, height)
        return (
            LayoutRect(x: x, y: y, w: w, h: height),
            LayoutRect(x: x, y: y + height, w: w, h: h - height)
        )
    }

    fileprivate func split(left width: Double) -> (LayoutRect, LayoutRect) {
        let width = min(w, width)
        return (
            LayoutRect(x: x, y: y, w: width, h: h),
            LayoutRect(x: x + width, y: y, w: w - width, h: h)
        )
    }
}
