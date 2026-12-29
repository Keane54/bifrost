// The state of the window layout: the frames, the stacks of tabs and the memory of the rects
// (docs/behaviour/windows.md). The layout is a value. Each action changes the value in place and
// tells if it changed.

// A frame on the canvas. It holds one panel, or a stack of tabs.
public struct LayoutFrame: Sendable, Equatable {
    public let id: FrameID
    public var panels: [PanelID]
    public var active: PanelID
    // The rect that the user set. The screen shows Geometry.shownRect(rect, bounds).
    public var rect: LayoutRect
    public var minimised: Bool
    public var locked: Bool

    package init(
        id: FrameID, panels: [PanelID], active: PanelID, rect: LayoutRect, minimised: Bool,
        locked: Bool
    ) {
        self.id = id
        self.panels = panels
        self.active = active
        self.rect = rect
        self.minimised = minimised
        self.locked = locked
    }

    // The frame after a panel leaves it, or nil when no panel stays. The active panel becomes
    // the tab to the left, or else the first tab.
    fileprivate func without(_ panel: PanelID) -> LayoutFrame? {
        guard let index = panels.firstIndex(of: panel) else { return self }
        var next = self
        next.panels.remove(at: index)
        guard let first = next.panels.first else { return nil }
        if active == panel { next.active = index > 0 ? next.panels[index - 1] : first }
        return next
    }
}

// A frame of a saved layout: a frame with no ID. A load gives each frame a new ID.
package struct SavedFrame: Sendable, Equatable {
    package var panels: [PanelID]
    package var active: PanelID
    package var rect: LayoutRect
    package var minimised: Bool
    package var locked: Bool

    package init(
        panels: [PanelID], active: PanelID, rect: LayoutRect, minimised: Bool, locked: Bool
    ) {
        self.panels = panels
        self.active = active
        self.rect = rect
        self.minimised = minimised
        self.locked = locked
    }
}

// A saved layout: the frames in z-order, the memory, and the sessions inside each Overview.
public struct LayoutSnapshot: Sendable, Equatable {
    package var frames: [SavedFrame]
    package var memory: [PanelID: LayoutRect]
    package var inside: [PanelID: OverviewSessions]

    // A file with more places of sessions than the layout keeps gives only that many. It doesn't
    // say which are the newest.
    package init(
        frames: [SavedFrame], memory: [PanelID: LayoutRect],
        inside: [PanelID: OverviewSessions] = [:]
    ) {
        self.frames = frames
        self.inside = inside
        let extra = memory.keys.filter(\.isOfSession).count - WindowLayout.maxSessionPlaces
        guard extra > 0 else {
            self.memory = memory
            return
        }
        let gone = Set(memory.keys.filter(\.isOfSession).sorted().prefix(extra))
        self.memory = memory.filter { !gone.contains($0.key) }
    }
}

extension PanelID {
    // A chat or a Show Info panel. Every session adds one, so the layout can't remember them all.
    fileprivate var isOfSession: Bool { kind == .chat || kind == .showInfo }
}

public enum WindowAction: Sendable, Equatable {
    case open(PanelID), close(PanelID), replace(PanelID, with: PanelID), closeActive
    case focus(FrameID), setRect(FrameID, LayoutRect), stack(FrameID, onto: FrameID)
    case unstack(PanelID, LayoutRect), activate(PanelID), minimise(FrameID), restore(FrameID)
    case lock(FrameID, Bool), bounds(LayoutSize), load(LayoutSnapshot)
    // Open a panel that nobody is waiting for, while somebody types: the focus stays where it is.
    case show(PanelID)
    // A click on the background of the canvas: no frame has the focus now.
    case dropFocus
    // Make a chat a tab of an Overview, put it beside the tabs there, or give it a panel of its
    // own, wherever it is now. Without an Overview it goes to the one used last, and without a
    // rect to where its panel was before.
    case tab(PanelID, in: PanelID? = nil), beside(PanelID, in: PanelID? = nil)
    case ownPanel(PanelID, at: LayoutRect? = nil)
    // A click on the list of an Overview: the keyboard leaves the session that had it in there.
    case focusList(PanelID)
    // How large the tiles of an Overview are next to its sessions.
    case sizeTiles(PanelID, TilesSize)
    // What the Overviews list all sessions with (Settings, Appearance).
    case list(OverviewList)
}

public struct WindowLayout: Sendable, Equatable {
    // A new panel with no memory moves this distance down and right while a frame that shows
    // has its rect.
    private static let step = 24.0
    // The most places of chats and Show Info panels in the memory, or ui-state.json would grow
    // until it's too large to save.
    package static let maxSessionPlaces = 200

    // In z-order: the last frame is on top.
    public private(set) var frames: [LayoutFrame] = []
    // The sessions inside each Overview, also of one that's closed, as they come back with it. A
    // chat is in one place at a time: a frame, or one Overview.
    package private(set) var inside: [PanelID: OverviewSessions] = [:]
    // The rect of each panel when it left a frame. A panel that opens again gets this rect.
    package private(set) var memory: [PanelID: LayoutRect] = [:]
    // The chats and Show Info panels in the memory, the newest last.
    private var sessionPlaces: [PanelID] = []
    package private(set) var bounds: LayoutSize
    // It isn't saved here, as it's a setting.
    package private(set) var list = OverviewList.tiles
    package private(set) var nextFrame = 1
    // False after a click on the background of the canvas (dropFocus): the frames keep their
    // z-order, but no frame has the focus. An action that brings a frame to the front (focus,
    // open, stack, unstack and restore) gives the focus back. Each other action keeps the value,
    // also a close, a minimise and a load.
    package private(set) var hasFocus = true
    // The frame that keeps the focus below a panel that came by itself (show), until an action
    // brings a frame to the front.
    private var keeper: FrameID?

    public init(bounds: LayoutSize) {
        self.bounds = bounds
    }

    // Applies the action. The result is false when the layout does not change, so no observer
    // acts and no save starts. A load always gives true.
    @discardableResult
    package mutating func apply(_ action: WindowAction) -> Bool {
        switch action {
        case .open(let panel): open(panel)
        case .close(let panel): close(panel)
        case .replace(let panel, let other): replace(panel, with: other)
        case .closeActive: closeActive()
        case .focus(let id): focus(id)
        case .setRect(let id, let rect): setRect(id, rect)
        case .stack(let id, let target): stack(id, onto: target)
        case .unstack(let panel, let rect): unstack(panel, rect)
        case .activate(let panel): activate(panel)
        case .minimise(let id): minimise(id)
        case .restore(let id): restore(id)
        case .lock(let id, let locked): lock(id, locked)
        case .bounds(let size): setBounds(size)
        case .load(let snapshot): load(snapshot)
        case .show(let panel): show(panel)
        case .dropFocus: dropFocus()
        case .tab(let chat, let overview): putInside(chat, overview) { $0.addTab(chat) }
        case .beside(let chat, let overview): putBeside(chat, overview)
        case .ownPanel(let chat, let rect): openOwnPanel(chat, at: rect)
        case .focusList(let overview): change(overview) { $0.dropFocus() }
        case .sizeTiles(let overview, let size): change(overview) { $0.tiles = size }
        case .list(let list): set(list)
        }
    }

    private mutating func set(_ new: OverviewList) -> Bool {
        guard new != list else { return false }
        list = new
        return true
    }

    // The top frame that shows (not minimised). While a panel that came by itself lies over the
    // frame somebody types in, that's still the frame they type in, so Close Panel closes that one.
    package var topFrame: LayoutFrame? {
        let shown = frames.filter { !$0.minimised }
        return shown.first { $0.id == keeper } ?? shown.last
    }

    // The frame that has the focus: the top frame that shows, or nil after a click on the
    // background. The focus look of the frames and the focus of the chats follow it.
    package var focusedFrame: LayoutFrame? { hasFocus ? topFrame : nil }

    // The frame that holds the panel.
    package func frame(of panel: PanelID) -> LayoutFrame? {
        frames.first { $0.panels.contains(panel) }
    }

    // The panel with the focus: the active one of the frame that has it, or the session in it that
    // the keyboard is in when that's an Overview.
    package var focusedPanel: PanelID? {
        focusedFrame.map { inside[$0.active]?.focus ?? $0.active }
    }

    // The Overview that has the chat, open or closed.
    package func overview(with chat: PanelID) -> PanelID? {
        inside.first { $0.value.contains(chat) }?.key
    }

    // True when the panel has a frame, or is in an Overview that has one.
    package func isOpen(_ panel: PanelID) -> Bool {
        frame(of: panel) != nil || overview(with: panel).flatMap(frame(of:)) != nil
    }

    // The chat that an action only goes to, as it's on the screen already in a panel of its own or
    // beside the tabs. A tab comes to the front, which is enough to see where it is.
    func place(from action: WindowAction) -> PanelID? {
        switch action {
        case .open(let chat) where chat.kind == .chat:
            isOpen(chat) && (frame(of: chat) != nil || isBeside(chat)) ? chat : nil
        case .beside(let chat, _): isOpen(chat) && isBeside(chat) ? chat : nil
        case .ownPanel(let chat, _): frame(of: chat) != nil ? chat : nil
        default: nil
        }
    }

    private func isBeside(_ chat: PanelID) -> Bool {
        inside.values.contains { $0.beside.contains(chat) }
    }

    // The Overview where a chat opens that has no panel of its own: the one it's in, or the one
    // used last. nil while no Overview is on the screen.
    package func overview(toOpen chat: PanelID) -> PanelID? {
        if let overview = overview(with: chat), frame(of: overview) != nil { return overview }
        return lastOverview
    }

    // The Overview used last that's on the screen, maybe behind another tab of its frame.
    package var lastOverview: PanelID? {
        for frame in frames.reversed() where !frame.minimised {
            if frame.active.kind == .overview { return frame.active }
            if let tab = frame.panels.first(where: { $0.kind == .overview }) { return tab }
        }
        return nil
    }

    // Each open panel once: those of the frames, and after an Overview the sessions in it.
    package var openPanels: [PanelID] {
        frames.flatMap(\.panels).flatMap { [$0] + (inside[$0]?.all ?? []) }
    }

    // The frames as the screen shows them, with each rect inside the current bounds.
    package var shownFrames: [LayoutFrame] {
        frames.map { frame in
            var shown = frame
            shown.rect = Geometry.shownRect(frame.rect, bounds: bounds)
            return shown
        }
    }

    // How the frame is shared out when an Overview is its active panel, else nil.
    package func room(of frame: LayoutFrame) -> OverviewRoom? {
        guard frame.active.kind == .overview else { return nil }
        return OverviewRoom(
            LayoutSize(w: frame.rect.w, h: frame.rect.h), list: list,
            sessions: inside[frame.active] ?? OverviewSessions(), isStack: frame.panels.count > 1)
    }

    // The part of the frame that moves it, on the canvas.
    package func titleBar(of frame: LayoutFrame) -> LayoutRect {
        // With only the tiles in it an Overview has the title bar of any other panel.
        guard let room = room(of: frame), room.tabs != nil || !room.hasTitleBar else {
            return Geometry.titleBar(frame.rect)
        }
        return room.titleBar.moved(by: frame.rect)
    }

    // The layout to save: the frames with no IDs, and the memory. The rects are the rects that
    // the user set, not the shown rects.
    package var snapshot: LayoutSnapshot {
        // Which session has the keyboard isn't saved, so a click in one is no change to save.
        var inside = inside
        for overview in inside.keys { inside[overview]?.dropFocus() }
        return LayoutSnapshot(
            frames: frames.map {
                SavedFrame(
                    panels: $0.panels, active: $0.active, rect: $0.rect, minimised: $0.minimised,
                    locked: $0.locked)
            }, memory: memory, inside: inside)
    }

    private func index(of id: FrameID) -> Int? { frames.firstIndex { $0.id == id } }

    private func index(holding panel: PanelID) -> Int? {
        frames.firstIndex { $0.panels.contains(panel) }
    }

    private var lastIndex: Int { frames.count - 1 }

    private mutating func remember(_ panel: PanelID, at rect: LayoutRect) {
        memory[panel] = rect
        guard panel.isOfSession else { return }
        sessionPlaces.removeAll { $0 == panel }
        sessionPlaces.append(panel)
        if sessionPlaces.count > Self.maxSessionPlaces { memory[sessionPlaces.removeFirst()] = nil }
    }

    private mutating func moveToTop(_ index: Int, as frame: LayoutFrame) {
        frames.remove(at: index)
        frames.append(frame)
    }

    // Give the focus back to the frames. True when they did not have it.
    private mutating func takeFocus() -> Bool {
        guard !hasFocus || keeper != nil else { return false }
        hasFocus = true
        keeper = nil
        return true
    }

    private mutating func dropFocus() -> Bool {
        guard hasFocus else { return false }
        hasFocus = false
        return true
    }

    // A chat goes to where it is, or it becomes a tab of the Overview. Any other panel, and a chat
    // with no Overview on the screen, has a frame.
    private mutating func open(_ panel: PanelID) -> Bool {
        guard panel.kind == .chat, index(holding: panel) == nil,
            let overview = overview(toOpen: panel)
        else {
            let left = leaveInside(panel)
            return openFrame(panel) || left
        }
        if inside[overview]?.contains(panel) == true {
            let raised = openFrame(overview)
            return change(overview) { $0.go(to: panel) } || raised
        }
        return putInside(panel, overview) { $0.addTab(panel) }
    }

    private mutating func openFrame(_ panel: PanelID) -> Bool {
        let gained = takeFocus()
        if let i = index(holding: panel) {
            var frame = frames[i]
            if frame.active == panel && !frame.minimised && i == lastIndex { return gained }
            frame.active = panel
            frame.minimised = false
            moveToTop(i, as: frame)
            return true
        }
        let rect: LayoutRect
        if let saved = memory[panel], saved.isFinite {
            rect = Geometry.clampRect(saved, bounds: bounds)
        } else {
            let centre = Geometry.centreRect(panel.kind.defaultSize, bounds: bounds)
            rect = freeRect(from: Geometry.clampRect(centre, bounds: bounds))
        }
        frames.append(
            LayoutFrame(
                id: FrameID(number: nextFrame), panels: [panel], active: panel, rect: rect,
                minimised: false, locked: false))
        nextFrame += 1
        return true
    }

    // A chat goes below the frame with the focus, as it would cover what's being typed. Any other
    // panel asks or tells something, so it goes on top. A panel that's a tab of that frame stays
    // behind the active tab. With no focus in the frames, none of them gets it.
    private mutating func show(_ panel: PanelID) -> Bool {
        let before = self
        // With an Overview on the screen it's a tab there, behind the one in front.
        if panel.kind == .chat, index(holding: panel) == nil,
            let overview = overview(toOpen: panel)
        {
            if inside[overview]?.contains(panel) == true { return false }
            _ = leaveInside(panel)
            return change(overview) { $0.addTab(panel, behind: true) }
        }
        _ = leaveInside(panel)
        guard let holder = focusedFrame else {
            _ = openFrame(panel)
            hasFocus = false
            return self != before
        }
        if holder.panels.contains(panel) { return false }
        if panel.kind == .chat {
            guard index(holding: panel) == nil else { return false }
            _ = openFrame(panel)
            let frame = frames.removeLast()
            frames.insert(frame, at: index(of: holder.id) ?? frames.count)
        } else {
            _ = openFrame(panel)
        }
        keeper = holder.id
        return self != before
    }

    // The first rect from the start rect, in steps down and right, that no frame that shows has.
    // The steps stop at the edge of the area.
    private func freeRect(from start: LayoutRect) -> LayoutRect {
        let shown = shownFrames.filter { !$0.minimised }.map(\.rect)
        var rect = start
        while shown.contains(rect) {
            let moved = LayoutRect(
                x: rect.x + Self.step, y: rect.y + Self.step, w: rect.w, h: rect.h)
            let next = Geometry.clampRect(moved, bounds: bounds)
            if next == rect { break }
            rect = next
        }
        return rect
    }

    private mutating func closeActive() -> Bool {
        guard let top = topFrame else { return false }
        return close(inside[top.active]?.focus ?? top.active)
    }

    // An Overview keeps its sessions, so they're back when it opens again.
    private mutating func close(_ panel: PanelID) -> Bool {
        guard let i = index(holding: panel) else { return leaveInside(panel) }
        let frame = frames[i]
        remember(panel, at: frame.rect)
        if let rest = frame.without(panel) { frames[i] = rest } else { frames.remove(at: i) }
        return true
    }

    // Puts the other panel in the place of the panel. The frame keeps its ID, rect and z-order.
    // When the other panel has a frame already, only the panel closes.
    private mutating func replace(_ panel: PanelID, with other: PanelID) -> Bool {
        guard panel != other else { return false }
        if let overview = overview(with: panel) {
            if isOpen(other) || other.kind != .chat { return close(panel) }
            _ = leaveInside(other)
            return change(overview) { $0.replace(panel, with: other) }
        }
        guard let i = index(holding: panel) else { return false }
        if isOpen(other) { return close(panel) }
        _ = leaveInside(other)
        var frame = frames[i]
        frame.panels = frame.panels.map { $0 == panel ? other : $0 }
        if frame.active == panel { frame.active = other }
        remember(panel, at: frames[i].rect)
        frames[i] = frame
        return true
    }

    // A minimised frame moves in the z-order, but it does not show, so it does not get the focus.
    private mutating func focus(_ id: FrameID) -> Bool {
        guard let i = index(of: id) else { return false }
        let gained = frames[i].minimised ? false : takeFocus()
        guard i != lastIndex else { return gained }
        let frame = frames[i]
        moveToTop(i, as: frame)
        return true
    }

    private mutating func setRect(_ id: FrameID, _ rect: LayoutRect) -> Bool {
        guard let i = index(of: id), !frames[i].locked, !frames[i].minimised, rect.isFinite else {
            return false
        }
        var clamped = Geometry.clampRect(rect, bounds: bounds)
        // A small window shows a large frame smaller. A side that wasn't resized keeps the size
        // the frame has, so it grows back with the window.
        let saved = frames[i].rect
        let shown = Geometry.shownRect(saved, bounds: bounds)
        if clamped.w == shown.w { clamped.w = saved.w }
        if clamped.h == shown.h { clamped.h = saved.h }
        if clamped == saved { return false }
        frames[i].rect = clamped
        return true
    }

    private mutating func stack(_ id: FrameID, onto targetID: FrameID) -> Bool {
        guard id != targetID, let s = index(of: id), let t = index(of: targetID) else {
            return false
        }
        let source = frames[s]
        var target = frames[t]
        if source.minimised || target.minimised || source.locked { return false }
        target.active = source.active
        target.panels += source.panels
        // Keep the rect of each source panel. A tear-out gives the panel this size again.
        for panel in source.panels { remember(panel, at: source.rect) }
        frames.removeAll { $0.id == id || $0.id == targetID }
        frames.append(target)
        _ = takeFocus()
        return true
    }

    private mutating func unstack(_ panel: PanelID, _ rect: LayoutRect) -> Bool {
        guard let i = index(holding: panel), frames[i].panels.count >= 2, !frames[i].locked,
            rect.isFinite, let rest = frames[i].without(panel)
        else { return false }
        remember(panel, at: frames[i].rect)
        frames[i] = rest
        frames.append(
            LayoutFrame(
                id: FrameID(number: nextFrame), panels: [panel], active: panel,
                rect: Geometry.clampRect(rect, bounds: bounds), minimised: false, locked: false))
        nextFrame += 1
        _ = takeFocus()
        return true
    }

    // Bring a tab to the front, of a frame or in an Overview. There it has the keyboard then.
    private mutating func activate(_ panel: PanelID) -> Bool {
        if let overview = overview(with: panel) { return change(overview) { $0.go(to: panel) } }
        guard let i = index(holding: panel), frames[i].active != panel else { return false }
        frames[i].active = panel
        return true
    }

    // MARK: - The sessions inside an Overview

    // Change the sessions of one Overview. True when that changed something.
    private mutating func change(
        _ overview: PanelID, _ step: (inout OverviewSessions) -> Void
    ) -> Bool {
        guard overview.kind == .overview else { return false }
        let old = inside[overview] ?? OverviewSessions()
        var new = old
        step(&new)
        guard new != old else { return false }
        inside[overview] = new
        return true
    }

    private mutating func leaveInside(_ panel: PanelID) -> Bool {
        guard let overview = overview(with: panel) else { return false }
        return change(overview) { $0.remove(panel) }
    }

    // Take the chat out of where it is, and give it its place in the Overview, which comes to the
    // front. Its own panel closes, and opens there again if it gets one again. With no Overview on
    // the screen it opens as it does then.
    private mutating func putInside(
        _ chat: PanelID, _ wanted: PanelID?, _ place: (inout OverviewSessions) -> Void
    ) -> Bool {
        guard chat.kind == .chat else { return false }
        guard let overview = wanted ?? overview(toOpen: chat), overview.kind == .overview else {
            return open(chat)
        }
        let before = self
        if index(holding: chat) != nil { _ = close(chat) }
        if self.overview(with: chat) != overview { _ = leaveInside(chat) }
        _ = openFrame(overview)
        _ = change(overview, place)
        return self != before
    }

    // One that's beside the tabs already keeps its place there.
    private mutating func putBeside(_ chat: PanelID, _ overview: PanelID?) -> Bool {
        if let holder = self.overview(with: chat), overview == nil || overview == holder,
            inside[holder]?.beside.contains(chat) == true
        {
            return open(chat)
        }
        return putInside(chat, overview) { $0.addBeside(chat) }
    }

    // One that has a panel already comes to the front, and moves there when there's a rect.
    private mutating func openOwnPanel(_ chat: PanelID, at rect: LayoutRect?) -> Bool {
        guard chat.kind == .chat else { return false }
        let before = self
        _ = leaveInside(chat)
        if index(holding: chat) == nil, let rect, rect.isFinite { remember(chat, at: rect) }
        _ = openFrame(chat)
        return self != before
    }

    private mutating func minimise(_ id: FrameID) -> Bool {
        guard let i = index(of: id), !frames[i].minimised else { return false }
        frames[i].minimised = true
        return true
    }

    private mutating func restore(_ id: FrameID) -> Bool {
        guard let i = index(of: id) else { return false }
        let gained = takeFocus()
        if !frames[i].minimised && i == lastIndex { return gained }
        var frame = frames[i]
        frame.minimised = false
        moveToTop(i, as: frame)
        return true
    }

    private mutating func lock(_ id: FrameID, _ locked: Bool) -> Bool {
        guard let i = index(of: id), frames[i].locked != locked else { return false }
        frames[i].locked = locked
        return true
    }

    // The bounds ignore a size that is not finite or that is below 1. The frame rects do not
    // change. A smaller area changes only the shown rects.
    private mutating func setBounds(_ size: LayoutSize) -> Bool {
        guard size.w.isFinite, size.h.isFinite, size.w >= 1, size.h >= 1, size != bounds else {
            return false
        }
        bounds = size
        return true
    }

    // Replaces the frames and the memory. A panel that an earlier frame has goes. A frame with
    // no panel or with a rect that is not finite goes, but its panels still count as seen. Settings
    // has a window of its own, so it goes too, and a frame that only had Settings with it. Each
    // frame keeps its rect as saved: the screen shows it inside the current bounds. A panel that
    // asks something, for trust or Heimdall's, stays on top of a layout without one, as closing it
    // would answer No.
    private mutating func load(_ snapshot: LayoutSnapshot) -> Bool {
        var seen = Set<PanelID>()
        var loaded: [LayoutFrame] = []
        var number = nextFrame
        for item in snapshot.frames {
            var panels: [PanelID] = []
            for panel in item.panels where panel != .settings && seen.insert(panel).inserted {
                panels.append(panel)
            }
            guard let first = panels.first, item.rect.isFinite else { continue }
            loaded.append(
                LayoutFrame(
                    id: FrameID(number: number), panels: panels,
                    active: panels.contains(item.active) ? item.active : first, rect: item.rect,
                    minimised: item.minimised, locked: item.locked))
            number += 1
        }
        for panel in [PanelID.trust, .heimdall] where !seen.contains(panel) {
            guard let frame = frame(of: panel) else { continue }
            loaded.append(
                LayoutFrame(
                    id: FrameID(number: number), panels: [panel], active: panel,
                    rect: frame.rect, minimised: frame.minimised, locked: frame.locked))
            number += 1
        }
        frames = loaded
        // A chat that has a frame isn't in an Overview too, and none is in two of them.
        inside = [:]
        for (overview, sessions) in snapshot.inside.sorted(by: { $0.key < $1.key }) {
            guard overview.kind == .overview else { continue }
            var good = sessions
            for chat in good.all where !seen.insert(chat).inserted { good.remove(chat) }
            good.dropFocus()
            if good != OverviewSessions() { inside[overview] = good }
        }
        memory = snapshot.memory
        sessionPlaces = memory.keys.filter(\.isOfSession).sorted()
        nextFrame = number
        return true
    }
}
