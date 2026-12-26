import BifrostChatTestSupport
import BifrostLayout

@testable import BifrostWindows

extension CanvasFixture {
    func view(_ id: FrameID) -> FrameView {
        guard let view = canvas.frameView(id) else { preconditionFailure("no view for \(id)") }
        return view
    }
}
