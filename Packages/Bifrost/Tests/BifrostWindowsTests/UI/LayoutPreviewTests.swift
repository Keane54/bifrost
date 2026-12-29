import AppKit
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The small Bifrost of Settings (docs/behaviour/settings.md, "The small Bifrost").
@Suite("layout preview", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct LayoutPreviewTests {
    @MainActor
    private final class Shown {
        let clock = ManualClock()
        let window: NSWindow
        let view: LayoutPreviewView

        init(_ mode: LayoutMode = .panels, _ look: OverviewLook = OverviewLook()) {
            UITestApp.prepare()
            let size = NSRect(x: 0, y: 0, width: 706, height: 320)
            window = NSWindow(
                contentRect: size, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: size)
            view = LayoutPreviewView(clock: clock, now: { Date(timeIntervalSince1970: 1_000_000) })
            view.frame = size
            choose(mode, look)
        }

        func choose(_ mode: LayoutMode, _ look: OverviewLook) {
            view.show(
                LayoutChoice(
                    mode: mode, overview: look, metrics: CanvasMetrics(interfaceScale: 100)))
        }

        func show() {
            window.contentView?.addSubview(view)
            view.layoutSubtreeIfNeeded()
        }

        func close() {
            window.contentView = nil
            window.close()
        }
    }

    // Nothing runs while nobody can see it, and it starts over for whoever comes back.
    @Test func itOnlyRunsWhileItIsSeen() async throws {
        let s = Shown()
        defer { s.close() }
        #expect(!s.view.timer.isRunning)
        s.show()
        #expect(s.view.timer.isRunning)
        let first = s.view.scene.sessions
        await s.clock.waitForSleepers(exactly: 1)
        s.clock.advance(by: LayoutPreviewView.pace)
        await waitUntil { s.view.scene.sessions != first }
        s.window.contentView?.isHidden = true
        #expect(!s.view.timer.isRunning)
        s.window.contentView?.isHidden = false
        #expect(s.view.timer.isRunning)
        expectEqual(s.view.scene.sessions, first)
        s.view.removeFromSuperview()
        #expect(!s.view.timer.isRunning)
    }

    // Whoever has just chosen something sees that first.
    @Test func aChoiceStartsTheWaitAgain() async throws {
        let s = Shown()
        defer { s.close() }
        s.show()
        let first = s.view.scene.sessions
        await s.clock.waitForSleepers(exactly: 1)
        s.clock.advance(by: .milliseconds(2_000))
        s.choose(.panels, OverviewLook(style: .tabs))
        await s.clock.waitForSleepers(exactly: 1)
        s.clock.advance(by: .milliseconds(2_000))
        // It would be awake by now if it still counted from before.
        await s.clock.waitForSleepers(exactly: 1)
        expectEqual(s.view.scene.sessions, first)
        s.clock.advance(by: .milliseconds(600))
        await waitUntil { s.view.scene.sessions != first }
    }

    // What's chosen has its room as in the main window, with the same calculation.
    @Test func itShowsWhatIsChosen() {
        let s = Shown()
        defer { s.close() }
        s.show()
        let scene = s.view.scene
        #expect(scene.room.hasTitleBar && !scene.tiles.tiles.isEmpty)
        for position in TabsPosition.allCases {
            for size in TabsSize.allCases {
                let look = OverviewLook(style: .tabs, position: position, size: size)
                s.choose(.panels, look)
                let list = scene.room.listBody
                if position == .top {
                    expectEqual(list.h, 33)
                } else {
                    expectEqual(list.w, size == .standard ? 210 : 38)
                }
                #expect(!scene.tabs.faces.isEmpty)
            }
        }
        s.choose(.fixed, OverviewLook())
        expectEqual(scene.choice.mode, .fixed)
    }

    // The tiles would be above the chat there, with too little height for both.
    @Test func inANarrowWindowTheTilesHaveAllOfIt() {
        let scene = PreviewScene()
        scene.start(now: 1_800_000_000_000)
        scene.fit(CGSize(width: 706, height: 320))
        expectEqual(scene.room.panes.count, 1)
        scene.fit(CGSize(width: 340, height: 150))
        expectEqual(scene.room.panes.count, 0)
        #expect(!scene.tiles.rows.isEmpty)
    }

    @Test func itTakesNoClicksAndNoKeys() {
        let s = Shown()
        defer { s.close() }
        s.show()
        #expect(s.window.contentView?.hitTest(NSPoint(x: 100, y: 100)) !== s.view)
        #expect(s.view.hitTest(NSPoint(x: 100, y: 100)) == nil)
        // Tab goes past it, also past what the views of the main window have in them.
        var parts: [NSView] = [s.view]
        while let part = parts.popLast() {
            #expect(!part.acceptsFirstResponder && !part.canBecomeKeyView, "\(type(of: part))")
            parts += part.subviews
        }
    }

    // For somebody to look at, in .build/pictures of the package.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let s = Shown()
        defer { s.close() }
        s.show()
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ name: String) async throws {
            try await Task.sleep(for: .seconds(0.8))
            s.view.layoutSubtreeIfNeeded()
            let image = try #require(Snapshot.image(of: s.view, background: .black))
            try Snapshot.png(image)?.write(to: folder.appending(path: "preview-\(name).png"))
        }
        try await save("tiles")
        for position in TabsPosition.allCases {
            for size in TabsSize.allCases {
                s.choose(.panels, OverviewLook(style: .tabs, position: position, size: size))
                try await save("\(position.rawValue)-\(size.rawValue)")
            }
        }
        s.choose(.fixed, OverviewLook())
        try await save("fixed")
    }
}
