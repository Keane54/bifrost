// The frames of the items of a SwiftUI list in an AppKit host, like the rows of the Reviews panel
// or the tabs of an Overview, and of the visible part of the list, in the list's coordinates (top
// left origin). The host finds the item under a right-click with them.
//
// SwiftUI makes every item disappear when the host leaves its window, for example while another
// tab of its frame is in front, and it doesn't report their frames again when the host comes back
// at the same size. So the frames stay while the host is out of its window, otherwise a
// right-click would find nothing. Only the items that have appeared since count, though: a lazy
// list draws just the items in view when the host comes back, and an item it no longer draws keeps
// an old frame that could sit over another item, for example after the items above it went.
import AppKit

@MainActor
package final class ItemFrames<ID: Hashable> {
    package var items: [ID: CGRect] = [:]
    package var visible: CGRect = .zero
    // The items that the list draws now: each one appeared and hasn't left since.
    package private(set) var appeared: Set<ID> = []
    // The host of the list, which the code that makes the host sets.
    package weak var host: NSView?

    package init() {}

    private var hostIsAway: Bool { host.map { $0.window == nil } ?? false }

    package func itemAppeared(_ id: ID) {
        appeared.insert(id)
    }

    // An item left the list: it scrolled out of view, it went, it became something else, or the
    // host left its window.
    package func itemLeft(_ id: ID) {
        appeared.remove(id)
        if !hostIsAway { items[id] = nil }
    }

    // True when the list draws the item now and its frame is known.
    package func isPlaced(_ id: ID) -> Bool {
        appeared.contains(id) && items[id] != nil
    }

    package func listLeft() {
        if !hostIsAway { visible = .zero }
    }

    // The item at the point among the items the list shows, in their order, or nil. Only an item
    // that the list draws now and that's in view can be at a point.
    package func item(at point: CGPoint, among shown: [ID]) -> ID? {
        guard visible.contains(point) else { return nil }
        return shown.first { isPlaced($0) && items[$0]?.contains(point) == true }
    }

    // The rect of the item in screen coordinates, or nil.
    package func screenRect(of id: ID) -> NSRect? {
        guard let host, let window = host.window, let rect = items[id] else { return nil }
        let local =
            host.isFlipped
            ? rect
            : NSRect(
                x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width,
                height: rect.height)
        return window.convertToScreen(host.convert(local, to: nil))
    }
}
