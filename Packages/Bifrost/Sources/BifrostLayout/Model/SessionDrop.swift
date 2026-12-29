// Where a session goes that's dragged, from the list of an Overview, a tab or a title
// (docs/behaviour/windows.md, "Sessions in the Overview").
package struct SessionDrop: Sendable, Equatable {
    package enum Place: Sendable, Equatable { case tab, beside, ownPanel }

    package var place: Place
    // The outline that shows it, on the canvas.
    package var rect: LayoutRect
    // What a release here does.
    package var action: WindowAction
}

// A session that's dragged, for the outline and for the name that goes along with the pointer.
package struct SessionDrag: Sendable, Equatable {
    package var chat: PanelID
    package var point: LayoutPoint
    package var drop: SessionDrop?
}

extension WindowLayout {
    // What a release of the chat at p would do, or nil when it would do nothing: outside the
    // canvas, on the list, or where the chat already is. frame is the one that moves with the
    // pointer.
    package func drop(of chat: PanelID, at p: LayoutPoint, moving frame: FrameID? = nil)
        -> SessionDrop?
    {
        guard p.x >= 0, p.y >= 0, p.x <= bounds.w, p.y <= bounds.h else { return nil }
        guard let under = Hit.frameAt(shownFrames, p, excluding: frame),
            let room = room(of: under)
        else { return frame == nil ? ownPanel(chat, at: p) : nil }
        let overview = under.active
        let inFrame = LayoutPoint(x: p.x - under.rect.x, y: p.y - under.rect.y)
        guard let tabs = room.tabs else {
            // With no session in it yet, it's a tab wherever it's dropped.
            return result(.tab, .tab(chat, in: overview), chat) { $0.panes.first?.rect }
        }
        // A bit more than the tabs, as they're low.
        let near = LayoutRect(x: tabs.x, y: tabs.y - 8, w: tabs.w, h: tabs.h + 12)
        if Geometry.contains(near, inFrame) {
            if inside[overview]?.tabs.contains(chat) == true { return nil }
            return result(.tab, .tab(chat, in: overview), chat) { $0.tabs }
        }
        guard room.panes.contains(where: { Geometry.contains($0.rect, inFrame) }),
            inside[overview]?.beside.contains(chat) != true,
            inside[overview]?.all != [chat]
        else { return nil }
        return result(.beside, .beside(chat, in: overview), chat) { room in
            room.panes.first { $0.panel == chat }?.rect
        }
    }

    // The outline is where the session is after the release, so the layout does it once to see.
    private func result(
        _ place: SessionDrop.Place, _ action: WindowAction, _ chat: PanelID,
        rect: (OverviewRoom) -> LayoutRect?
    ) -> SessionDrop? {
        var next = self
        next.apply(action)
        guard let overview = next.overview(with: chat), let frame = next.frame(of: overview),
            let shown = next.shownFrames.first(where: { $0.id == frame.id }),
            let rect = next.room(of: shown).flatMap(rect)
        else { return nil }
        return SessionDrop(place: place, rect: rect.moved(by: shown.rect), action: action)
    }

    private func ownPanel(_ chat: PanelID, at p: LayoutPoint) -> SessionDrop {
        let size = chat.kind.defaultSize
        let rect = Hit.tearOutRect(
            at: p, saved: memory[chat], stack: LayoutRect(x: 0, y: 0, w: size.w, h: size.h),
            bounds: bounds)
        let shown = Geometry.shownRect(rect, bounds: bounds)
        return SessionDrop(place: .ownPanel, rect: shown, action: .ownPanel(chat, at: shown))
    }
}
