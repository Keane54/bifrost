// The headers of the sessions inside an Overview, as plain values (docs/behaviour/windows.md,
// "Sessions in the Overview"). SessionPanes shows them.
import BifrostLayout

// What a tab or a title says about its session.
struct SessionHead: Sendable, Equatable {
    var panel: PanelID
    var name: String
    var project = ""
    // nil until the session list has loaded.
    var sign: OverviewLine.Sign?
    var isDismissed = false
}

enum SessionTabs {
    static let most = 230.0
    static let least = 44.0

    // Each tab is as wide as its name wants, and when that's too much for the room all of them give
    // up the same share. They all stay in view, so with a lot of them they get smaller than least.
    static func widths(_ wanted: [Double], in room: Double, most: Double = most) -> [Double] {
        var widths = wanted.map { min($0, most) }
        guard widths.reduce(0, +) > room else { return widths }
        let least = min(least, room / Double(widths.count))
        var free = Set(widths.indices)
        while !free.isEmpty {
            let taken = widths.indices.filter { !free.contains($0) }.map { widths[$0] }
            let share =
                (room - taken.reduce(0, +)) / free.map { min(wanted[$0], most) }.reduce(0, +)
            let small = free.filter { min(wanted[$0], most) * share < least }
            for index in free {
                widths[index] = small.contains(index) ? least : min(wanted[index], most) * share
            }
            if small.isEmpty { break }
            free.subtract(small)
        }
        return widths
    }
}
