// The sessions inside an Overview (docs/behaviour/windows.md, "Sessions in the Overview"): the ones
// with a tab, and up to two beside the tabs. They belong to the Overview and not to its frame, so
// they go along when it's stacked, torn out or closed.
public struct OverviewSessions: Sendable, Equatable {
    // One more puts the first of them back with the tabs.
    package static let maxBeside = 2

    package private(set) var tabs: [PanelID] = []
    // The tab in front. There's one as long as there are tabs.
    package private(set) var front: PanelID?
    package private(set) var beside: [PanelID] = []
    // The session with the keyboard, or nil while the list of the Overview has it. It isn't saved.
    package private(set) var focus: PanelID?
    // How large somebody dragged the tiles.
    package var tiles = TilesSize()

    package init() {}

    // The saved ones. Only chats can be in here, each of them once, and there's always a tab.
    package init(tabs: [PanelID], front: PanelID?, beside: [PanelID], tiles: TilesSize) {
        var seen = Set<PanelID>()
        func good(_ panels: [PanelID]) -> [PanelID] {
            panels.filter { $0.kind == .chat && seen.insert($0).inserted }
        }
        self.tabs = good(tabs)
        let others = good(beside)
        self.beside = Array(others.prefix(Self.maxBeside))
        self.tabs += others.dropFirst(Self.maxBeside)
        self.front = self.tabs.first { $0 == front } ?? self.tabs.first
        self.tiles = tiles
        fillTabs()
    }

    package var all: [PanelID] { tabs + beside }
    // The ones on screen: the tab in front, then those beside it.
    package var shown: [PanelID] { (front.map { [$0] } ?? []) + beside }

    package func contains(_ panel: PanelID) -> Bool {
        tabs.contains(panel) || beside.contains(panel)
    }

    // A new tab at the end, or the tab of one that was beside. behind keeps the tab in front.
    mutating func addTab(_ panel: PanelID, behind: Bool = false) {
        remove(panel)
        tabs.append(panel)
        if behind, front != nil { return }
        front = panel
        if !behind { focus = panel }
    }

    mutating func addBeside(_ panel: PanelID) {
        remove(panel)
        beside.append(panel)
        if beside.count > Self.maxBeside { tabs.append(beside.removeFirst()) }
        focus = panel
        fillTabs()
    }

    // Bring one that's in here to the front, with the keyboard.
    mutating func go(to panel: PanelID) {
        if tabs.contains(panel) { front = panel } else if !beside.contains(panel) { return }
        focus = panel
    }

    mutating func dropFocus() { focus = nil }

    // Take one out. The tab to its left comes to the front, or else the first one, and that has the
    // keyboard then if this one had it.
    mutating func remove(_ panel: PanelID) {
        if let index = tabs.firstIndex(of: panel) {
            tabs.remove(at: index)
            if front == panel { front = tabs.isEmpty ? nil : tabs[max(0, index - 1)] }
        }
        beside.removeAll { $0 == panel }
        fillTabs()
        if focus == panel { focus = front }
    }

    mutating func replace(_ panel: PanelID, with other: PanelID) {
        tabs = tabs.map { $0 == panel ? other : $0 }
        beside = beside.map { $0 == panel ? other : $0 }
        if front == panel { front = other }
        if focus == panel { focus = other }
    }

    // With no tab left, the first one beside them takes their place.
    private mutating func fillTabs() {
        guard tabs.isEmpty, !beside.isEmpty else { return }
        tabs = [beside.removeFirst()]
        front = tabs[0]
    }
}

// How wide the tiles are beside the sessions, and how high above them. nil until somebody drags the
// line between them.
public struct TilesSize: Sendable, Equatable {
    package var width: Double?
    package var height: Double?

    package init(width: Double? = nil, height: Double? = nil) {
        self.width = width
        self.height = height
    }
}
