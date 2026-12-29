// Something in an Overview that can be pressed, in the tiles as well as in the folder tabs.
package enum OverviewTarget: Hashable, Sendable {
    // The heading of a tile, or the tab of a whole category.
    case heading(TileKind)
    case spot(OverviewSpot)
    // Those there's no room for.
    case more(TileKind)
    // The button for all of a large tile.
    case all(TileKind)
    // The tab that says what went wrong.
    case problem
}
