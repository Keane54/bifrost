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

// A saved layout: the frames in z-order and the memory.
public struct LayoutSnapshot: Sendable, Equatable {
    package var frames: [SavedFrame]
    package var memory: [PanelID: LayoutRect]

    // A file with more places of sessions than the layout keeps gives only that many. It doesn't
    // say which are the newest.
    package init(frames: [SavedFrame], memory: [PanelID: LayoutRect]) {
        self.frames = frames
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
    // The rect of each panel when it left a frame. A panel that opens again gets this rect.
    package private(set) var memory: [PanelID: LayoutRect] = [:]
    // The chats and Show Info panels in the memory, the newest last.
    private var sessionPlaces: [PanelID] = []
    package private(set) var bounds: LayoutSize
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
        }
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

    // The frames as the screen shows them, with each rect inside the current bounds.
    package var shownFrames: [LayoutFrame] {
        frames.map { frame in
            var shown = frame
            shown.rect = Geometry.shownRect(frame.rect, bounds: bounds)
            return shown
        }
    }

    // The layout to save: the frames with no IDs, and the memory. The rects are the rects that
    // the user set, not the shown rects.
    package var snapshot: LayoutSnapshot {
        LayoutSnapshot(
            frames: frames.map {
                SavedFrame(
                    panels: $0.panels, active: $0.active, rect: $0.rect, minimised: $0.minimised,
                    locked: $0.locked)
            }, memory: memory)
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

    private mutating func open(_ panel: PanelID) -> Bool {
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
        guard let holder = focusedFrame else {
            _ = open(panel)
            hasFocus = false
            return self != before
        }
        if holder.panels.contains(panel) { return false }
        if panel.kind == .chat {
            guard index(holding: panel) == nil else { return false }
            _ = open(panel)
            let frame = frames.removeLast()
            frames.insert(frame, at: index(of: holder.id) ?? frames.count)
        } else {
            _ = open(panel)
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
        return close(top.active)
    }

    private mutating func close(_ panel: PanelID) -> Bool {
        guard let i = index(holding: panel) else { return false }
        let frame = frames[i]
        remember(panel, at: frame.rect)
        if let rest = frame.without(panel) { frames[i] = rest } else { frames.remove(at: i) }
        return true
    }

    // Puts the other panel in the place of the panel. The frame keeps its ID, rect and z-order.
    // When the other panel has a frame already, only the panel closes.
    private mutating func replace(_ panel: PanelID, with other: PanelID) -> Bool {
        guard panel != other, let i = index(holding: panel) else { return false }
        if index(holding: other) != nil { return close(panel) }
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

    private mutating func activate(_ panel: PanelID) -> Bool {
        guard let i = index(holding: panel), frames[i].active != panel else { return false }
        frames[i].active = panel
        return true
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
        memory = snapshot.memory
        sessionPlaces = memory.keys.filter(\.isOfSession).sorted()
        nextFrame = number
        return true
    }
}
