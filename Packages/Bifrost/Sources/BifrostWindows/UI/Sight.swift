import AppKit

// Tells a view whether somebody can see it, so its timer rests while nobody can: the view is in no
// window, its window is covered, minimised or closed, or a view above it is hidden, as in a
// minimised frame. A window that hasn't been on the screen yet counts as seen. The view calls
// followWindow() when it moves to a window or out of one, and look() when it hides or unhides.
@MainActor
final class Sight: NSObject {
    private(set) var isSeen = false
    private weak var view: NSView?
    private let changed: @MainActor (Bool) -> Void
    private var covered = false
    private var hasLooked = false

    init(of view: NSView, changed: @escaping @MainActor (Bool) -> Void) {
        self.view = view
        self.changed = changed
        super.init()
    }

    func followWindow() {
        let name = NSWindow.didChangeOcclusionStateNotification
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
        covered = false
        if let window = view?.window {
            covered = window.isVisible && !window.occlusionState.contains(.visible)
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged), name: name, object: window)
        }
        look()
    }

    func look() {
        guard let view else { return }
        let seen = view.window != nil && !covered && !view.isHiddenOrHasHiddenAncestor
        guard seen != isSeen || !hasLooked else { return }
        isSeen = seen
        hasLooked = true
        changed(seen)
    }

    // AppKit posts this on the main thread.
    @objc private func occlusionChanged() {
        covered = view?.window?.occlusionState.contains(.visible) != true
        look()
    }
}
