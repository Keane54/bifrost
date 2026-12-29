import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostLook

// The movement of what's shown (docs/behaviour/look.md, "Movement"): one thing slides, one goes and
// one is new. The pictures are of the moment after the change, so what's animated is still at its
// start there.
@MainActor
@Suite("movement", .testTimeLimit, .tags(.window))
struct MovementTests {
    init() { UITestApp.prepare() }

    // What Movement.run does with Reduce motion too.
    @Test func withoutASlideEverythingIsInItsPlaceAtOnce() throws {
        let change = try change { model in
            Movement.run(5, slides: false) { model.isAfter = true }
        }
        expectEqual(Snapshot.differingPixels(change.shown, change.end), 0)
    }

    @Test func aSlideStartsWhereItWas() throws {
        let change = try change { model in
            withTransaction(Transaction(animation: Movement.ease(5))) { model.isAfter = true }
        }
        #expect((Snapshot.differingPixels(change.shown, change.end) ?? 0) > 500)
    }

    private func change(_ change: (Things.Model) -> Void) throws -> (shown: CGImage, end: CGImage) {
        let model = Things.Model()
        let view = window(model)
        _ = try image(view)
        change(model)
        let end = Things.Model()
        end.isAfter = true
        return (try image(view), try image(window(end)))
    }

    private func window(_ model: Things.Model) -> NSView {
        let view = NSHostingView(rootView: Things(model: model))
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 60)
        let window = SnapshotWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return view
    }

    private func image(_ view: NSView) throws -> CGImage {
        view.layoutSubtreeIfNeeded()
        return try #require(Snapshot.image(of: view, background: .black))
    }
}

private struct Things: View {
    @MainActor @Observable final class Model { var isAfter = false }

    let model: Model

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white.frame(width: 20, height: 20).offset(x: model.isAfter ? 60 : 0)
            if model.isAfter {
                Color.white.frame(width: 20, height: 20).offset(y: 40)
                    .transition(.fade(in: 5, after: 5))
            } else {
                Color.white.frame(width: 20, height: 20).offset(x: 60, y: 40)
                    .transition(.fade())
            }
        }
        .frame(width: 100, height: 60, alignment: .topLeading)
    }
}
