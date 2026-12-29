// How an Overview shows the sessions, as chosen in Settings (docs/behaviour/overview.md, "Live
// tiles or folder tabs").
import BifrostLayout

package enum OverviewStyle: String, Sendable, Codable, CaseIterable {
    case tiles, tabs
}

package enum TabsPosition: String, Sendable, Codable, CaseIterable {
    case top, side
}

package enum TabsSize: String, Sendable, Codable, CaseIterable {
    case standard, compact
}

package struct OverviewLook: Sendable, Equatable {
    package var style = OverviewStyle.tiles
    // Both only count for the tabs.
    package var position = TabsPosition.top
    package var size = TabsSize.standard

    package init(
        style: OverviewStyle = .tiles, position: TabsPosition = .top, size: TabsSize = .standard
    ) {
        self.style = style
        self.position = position
        self.size = size
    }

    // The strip of the tabs: how high it is along the top, or how wide at the side.
    package static let topStrip = 33.0
    package static let sideStrip = (standard: 210.0, compact: 38.0)

    // What takes its room from the sessions in the Overview.
    package var list: OverviewList {
        switch (style, position) {
        case (.tiles, _): .tiles
        case (.tabs, .top): .top(Self.topStrip)
        case (.tabs, .side):
            .side(size == .compact ? Self.sideStrip.compact : Self.sideStrip.standard)
        }
    }
}
