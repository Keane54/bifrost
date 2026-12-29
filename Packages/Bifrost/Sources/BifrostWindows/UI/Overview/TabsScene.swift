// What the folder tabs of an Overview show now (docs/behaviour/overview.md, "Folder tabs"): each
// tab at its place, and the sessions behind it for the card with its list. TabsCanvas draws the
// tabs, and OverviewListView has the pointer and the keyboard. The small Overview in Settings has a
// scene of its own.
import AppKit
import BifrostLayout
import BifrostLook
import Observation

@MainActor
@Observable
package final class TabsScene {
    struct Face: Identifiable, Equatable {
        // The line at its edge.
        enum Edge { case attention, error, new, quiet }

        var id: OverviewTarget
        var rect: LayoutRect
        var hasName: Bool
        var sign: OverviewLine.Sign?
        var name: String
        var count: String?
        var edge = Edge.quiet
        // It came while somebody could see it.
        var isNew = false
    }

    struct ListRow: Identifiable, Equatable {
        var id: OverviewSpot
        var line: OverviewLine
    }

    private(set) var faces: [Face] = []
    private(set) var strip = LayoutRect(x: 0, y: 0, w: 0, h: 0)
    private(set) var look = OverviewLook(style: .tabs)
    // True while the Overview has folder tabs and not the tiles.
    var isShown = false
    var metrics = CanvasMetrics(interfaceScale: 100)
    var pointed: OverviewTarget?
    var pressed: OverviewTarget?
    var selected: OverviewSpot?
    // The tab whose card shows.
    var open: OverviewTarget?
    var hasKeyboard = false
    private(set) var problem: OverviewProblem?
    private(set) var lines: [OverviewSpot: OverviewLine] = [:]
    private(set) var shown = OverviewTiles(rows: [])

    @ObservationIgnored package private(set) var tabs: FolderTabs?
    @ObservationIgnored private(set) var size = LayoutSize(w: 0, h: 0)
    @ObservationIgnored private let measures = TileMeasures()

    package init() {}

    // MARK: - What it shows

    func show(
        _ tiles: OverviewTiles, lines: [OverviewSpot: OverviewLine], problem: OverviewProblem?,
        in size: LayoutSize, look: OverviewLook, slides: Bool = true
    ) {
        let known = Set(faces.map(\.id))
        let isFirst = faces.isEmpty
        let isSeen = slides && !isFirst && look == self.look
        let kinds = TileKind.tabs.dropFirst().compactMap { tiles[$0] }
        let tabs = measures.measure {
            let urgent = tiles[.attention]?.spots ?? []
            var others: [FolderTabs.Label] = kinds.map {
                .init(
                    .heading($0.kind), nameWidth: measures.width($0.kind.title),
                    countWidth: measures.width("\($0.count)"))
            }
            if let problem {
                others.insert(.init(.problem, nameWidth: measures.width(problem.title)), at: 0)
            }
            return FolderTabs(
                urgent: urgent.map {
                    .init(.spot($0), nameWidth: measures.width(lines[$0]?.name ?? ""))
                },
                others: others, in: size, look: look,
                moreWidth: measures.width("+\(urgent.count) more") + 25)
        }
        let isMoved = tabs != self.tabs
        (self.tabs, self.size) = (tabs, size)
        Movement.run(Movement.row, slides: slides && !isFirst && isMoved) {
            (shown, self.lines, self.problem) = (tiles, lines, problem)
            if look != self.look { self.look = look }
            if strip != tabs.strip { strip = tabs.strip }
            let faces = tabs.tabs.map { tab in
                var face = face(tab, hidden: tabs.hidden)
                if case .spot = tab.target {
                    let old = self.faces.first { $0.id == tab.target }
                    face.isNew = old?.isNew ?? (isSeen && !known.contains(tab.target))
                }
                return face
            }
            if faces != self.faces { self.faces = faces }
        }
    }

    // While somebody's pointer is on the tabs they stay, and only say something else. The numbers
    // are those of now.
    func say(
        _ lines: [OverviewSpot: OverviewLine], counts: [TileKind: Int]?,
        problem: OverviewProblem?
    ) {
        Movement.run(0, slides: false) {
            if lines != self.lines { self.lines = lines }
            self.problem = problem ?? self.problem
            for index in faces.indices {
                switch faces[index].id {
                case .spot(let spot):
                    let face = Self.face(lines[spot], faces[index])
                    if face != faces[index] { faces[index] = face }
                case .heading(let kind):
                    guard let count = counts.map({ "\($0[kind] ?? 0)" }) else { continue }
                    if faces[index].count != count { faces[index].count = count }
                case .more, .all, .problem: break
                }
            }
        }
    }

    private func face(_ tab: FolderTabs.Tab, hidden: Int) -> Face {
        var face = Face(id: tab.target, rect: tab.rect, hasName: tab.hasName, name: "")
        switch tab.target {
        case .spot(let spot): face = Self.face(lines[spot], face)
        case .heading(let kind), .all(let kind):
            face.sign = kind.sign
            face.name = kind.title
            face.count = "\(shown[kind]?.count ?? 0)"
            face.edge = kind == .newResponse ? .new : .quiet
        case .more:
            face.name = "more"
            face.count = "+\(hidden)"
            face.edge = .attention
        case .problem:
            face.sign = .state(problem?.isError == false ? .waiting : .error)
            face.name = problem?.title ?? ""
            face.edge = problem?.isError == false ? .quiet : .error
        }
        return face
    }

    private static func face(_ line: OverviewLine?, _ face: Face) -> Face {
        var face = face
        guard let line else { return face }
        face.name = line.name
        face.sign = line.sign
        face.edge = line.sign == .state(.error) ? .error : .attention
        return face
    }

    // The sessions behind a tab, for its card.
    func list(of target: OverviewTarget) -> [ListRow] {
        let kind: TileKind? =
            switch target {
            case .heading(let kind), .more(let kind), .all(let kind): kind
            case .spot, .problem: nil
            }
        return (kind.flatMap { shown[$0]?.spots } ?? []).compactMap { spot in
            lines[spot].map { ListRow(id: spot, line: $0) }
        }
    }

    // The tab that a session is behind.
    package func tab(of spot: OverviewSpot) -> OverviewTarget? {
        guard let tabs, let kind = shown.kind(of: spot) else { return nil }
        if tabs[.spot(spot)] != nil { return .spot(spot) }
        return kind == .attention ? .more(.attention) : .heading(kind)
    }

    // MARK: - What's where

    // What's at a point, in layout units.
    package func target(at point: LayoutPoint) -> OverviewTarget? {
        tabs?.tabs.first { Geometry.contains($0.rect, point) }?.target
    }

    package func rect(of target: OverviewTarget) -> LayoutRect? { tabs?[target]?.rect }
}

extension TileKind {
    // The sign of the whole category.
    var sign: OverviewLine.Sign {
        switch self {
        case .attention: .state(.asks)
        case .newResponse: .newResponse
        case .working: .state(.working)
        case .pulls: .pulls(.review)
        case .idle: .state(.finished)
        case .parked: .state(.parked)
        case .dismissed: .dismissed
        }
    }
}
