import AppKit
import BifrostLook
import SwiftUI

// The host of a panel body that works only while somebody can see it: the Performance and the
// Service status panel. It tells its owner each change that can change whether the body shows (a
// move to a window or out of it, a hide or an unhide of the body or of a frame above it, and a
// change of the occlusion of the window) and each change of the key state of the window.
@MainActor
final class ShownHost<Content: View>: PassiveHostingView<Content> {
    var onChange: (@MainActor () -> Void)?
    // The task that follows the notifications of the window.
    private var windowFollow: Task<Void, Never>?

    // True while the body is in a window that is on the screen, with no hidden view above it. A
    // back tab is in no window, and a minimised frame is hidden.
    var shows: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    // True while the window of the body is the key window.
    var focused: Bool { window?.isKeyWindow ?? false }

    // A host that goes with no release leaves no follow of its window.
    isolated deinit {
        windowFollow?.cancel()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followWindow()
        onChange?()
    }

    override func viewDidHide() {
        super.viewDidHide()
        onChange?()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        onChange?()
    }

    // End the follow of the window. The owner calls it when it releases the body.
    func stopFollowing() {
        endFollow()
        onChange = nil
    }

    // Follow the key state and the occlusion of the window of now, until the body moves to
    // another window or the owner stops it. One task follows the three notifications: a child
    // task of its group reads each of them.
    private func followWindow() {
        endFollow()
        guard let window, onChange != nil else { return }
        let center = NotificationCenter.default
        let streams = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ].map { center.notifications(named: $0, object: window) }
        let report: @MainActor () -> Void = { [weak self] in self?.onChange?() }
        windowFollow = Task {
            await withDiscardingTaskGroup { group in
                for stream in streams {
                    group.addTask {
                        for await _ in stream { await report() }
                    }
                }
            }
        }
    }

    private func endFollow() {
        windowFollow?.cancel()
        windowFollow = nil
    }
}
