import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostTestSupport

@testable import BifrostWindows

// A BifrostWindow of the tests with the backing scale of the snapshots (SnapshotWindow), so the
// views in it draw at scale 2 also on the 1x screen of a CI runner.
class SnapshotBifrostWindow: BifrostWindow, SnapshotScaled {
    override var backingScaleFactor: CGFloat { CGFloat(Snapshot.scale) }
}

extension CanvasFixture {
    // In a BifrostWindow, which gives each key down to an open Bifrost menu, as the main window
    // does.
    static func inBifrostWindow(settings: CanvasSettings = CanvasSettings()) -> CanvasFixture {
        CanvasFixture(settings: settings) {
            SnapshotBifrostWindow(
                contentRect: $0, styleMask: [.borderless], backing: .buffered, defer: false)
        }
    }

    func view(_ id: FrameID) -> FrameView {
        guard let view = canvas.frameView(id) else { preconditionFailure("no view for \(id)") }
        return view
    }
}
