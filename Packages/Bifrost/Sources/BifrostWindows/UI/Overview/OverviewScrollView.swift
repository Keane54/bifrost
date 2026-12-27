// The scroll view of an Overview: the lines above the table (OverviewTopView), then the header and
// the rows. The lines scroll away with the rows, and the header stops at the top, so a long list
// of questions never leaves the rows without room.
//
// The table and its header stay AppKit's own. The lines take their room as a content inset, which
// moves the header down by as much, and place() keeps the header and the lines where the scroll
// position puts them. With no lines this is a plain scroll view.
import AppKit

@MainActor
package final class OverviewScrollView: NSScrollView {
    package private(set) var topView: OverviewTopView?
    package private(set) var topHeight: CGFloat = 0
    // The lines have another width now, so they have to be drawn again.
    var widthChanged: (() -> Void)?
    private var tiledWidth: CGFloat = 0

    // Put the lines over the rows and under the scroll bars.
    func addTop(_ view: OverviewTopView) {
        automaticallyAdjustsContentInsets = false
        clipsToBounds = true
        topView = view
        addSubview(view, positioned: .above, relativeTo: contentView)
    }

    // The width the lines have: what shows of the rows.
    package var shownWidth: CGFloat {
        max(0, contentView.frame.width - contentView.contentInsets.right)
    }

    private var headerHeight: CGFloat {
        (documentView as? NSTableView)?.headerView?.frame.height ?? 0
    }

    // How far the lines and the rows are scrolled, 0 at the very top.
    private var scrolled: CGFloat { contentView.bounds.minY + topHeight + headerHeight }

    // The lines have a new height. At the very top the list stays at the top, so what's new shows.
    // Anywhere else the rows stay where they are.
    func setTopHeight(_ height: CGFloat) {
        guard height != topHeight else { return place() }
        let wasAtTop = scrolled <= 0
        let rows = contentView.bounds.minY
        topHeight = height
        contentInsets.top = height
        // The scroll bar has the whole height, not only what's under the lines.
        scrollerInsets.top = -height
        tile()
        scroll(to: wasAtTop ? -(height + headerHeight) : rows)
        place()
    }

    private func scroll(to y: CGFloat) {
        let wanted = NSRect(
            origin: NSPoint(x: contentView.bounds.minX, y: y), size: contentView.bounds.size)
        let target = contentView.constrainBoundsRect(wanted).origin
        guard target != contentView.bounds.origin else { return }
        contentView.scroll(to: target)
        reflectScrolledClipView(contentView)
    }

    // Scroll as little as it takes to show the row below the header.
    func show(row: Int) {
        guard let table = documentView as? NSTableView, row >= 0, row < table.numberOfRows else {
            return
        }
        let place = table.rect(ofRow: row)
        let shown = contentView.bounds
        let header = headerHeight + max(0, topHeight - scrolled)
        if place.minY < shown.minY + header {
            scroll(to: place.minY - headerHeight)
        } else if place.maxY > shown.maxY {
            scroll(to: place.maxY - shown.height)
        }
    }

    // Scroll as little as it takes to show a line above the header, or to the top for the first.
    func show(top line: NSRect, isFirst: Bool) {
        let start = -(topHeight + headerHeight)
        if isFirst {
            scroll(to: start)
        } else if line.minY < scrolled {
            scroll(to: start + line.minY)
        } else if line.maxY > scrolled + contentView.bounds.height {
            scroll(to: start + line.maxY - contentView.bounds.height)
        }
    }

    // A scroll bar with a width of its own comes and goes with the number of rows, and also when
    // somebody connects a mouse.
    override package func tile() {
        super.tile()
        place()
        guard shownWidth != tiledWidth else { return }
        tiledWidth = shownWidth
        widthChanged?()
    }

    // Each scroll comes through here.
    override package func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        place()
    }

    private func place() {
        guard let top = topView else { return }
        let header = min(topHeight, max(0, topHeight - scrolled))
        if topHeight > 0, let clip = (documentView as? NSTableView)?.headerView?.superview,
            clip.frame.minY != header
        {
            clip.setFrameOrigin(NSPoint(x: clip.frame.minX, y: header))
        }
        let place = NSRect(x: 0, y: header - topHeight, width: shownWidth, height: topHeight)
        if top.frame != place { top.frame = place }
    }
}
