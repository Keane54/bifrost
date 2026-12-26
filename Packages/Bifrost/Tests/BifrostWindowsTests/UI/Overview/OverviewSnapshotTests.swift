import AppKit
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostLook
@testable import BifrostWindows

// The snapshot of the Overview body, and the self-test of the image compare (Snapshot). The rows
// are test rows: no real session name or folder.
@Suite("Overview snapshot", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewSnapshotTests {
    private let snapshot = Snapshot(bundle: .module, target: "BifrostWindowsTests")
    private let ground = ThemeTokens.panel(transparency: 0).nsColor

    // Three rows of the All tab: a working row that is selected, a watched row with a yellow box
    // and a priority, and an external idle row in another project. The Priority column is on.
    @Test func theOverviewWithThreeRowsMatchesItsSnapshot() async throws {
        let wall = TestWallClock()
        let now = wall.milliseconds
        let working = overviewRow(
            1, name: "alpha", state: .working, cwd: "/work/demo/app", lastActivity: now - 5_000)
        var alert = overviewRow(
            2, name: "bravo", state: .needsYou, cwd: "/work/demo/app", lastActivity: now - 90_000)
        alert.alert = .yellow(since: now - 90_000)
        alert.watch = RowWatch(colour: .lightBlue, order: 0)
        alert.priority = .p2
        let external = overviewRow(
            3, name: "charlie", kind: .external, cwd: "/work/other/tool",
            lastActivity: now - 7_200_000)
        let p = try await OverviewParts(
            rows: [working, alert, external], size: NSSize(width: 700, height: 148))
        p.update(.toggleColumn(p.tab.id, .priority))
        p.selection.selectedId = working.sessionId
        // A still flash: the image shows the brackets at full opacity.
        p.model.rowFlash = false
        await p.settle()
        let name = "overview-three-rows"
        snapshot.check(
            p.body, named: Self.hasHeaderLine ? name + "-macos-27-0" : name, background: ground)
    }

    // AppKit in macOS 27.0, which GitHub's runner has, draws a thin line of its own under the
    // column titles. Neither 26 nor 27.3 does, so there the picture above is another one, and the
    // two below, which are about what's above the titles, aren't compared.
    private nonisolated static var hasHeaderLine: Bool {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return system.majorVersion == 27 && system.minorVersion == 0
    }

    // Above the table: a selected question with its choices, a command, an agent's approval and
    // the pull requests. Under it are the rows with their states and the keys at the bottom.
    @Test(.disabled(if: Self.hasHeaderLine))
    func requiresAttentionMatchesItsSnapshot() async throws {
        let now = TestWallClock().milliseconds
        let activities: [(String, SessionActivity)] = [
            ("retry-key", .testQuestion(now: now)), ("vat-report", .testApproval(now: now)),
            ("stock-count", .testApproval(now: now, agent: "Prices of last year")),
            ("basket", .testWorking(now: now)), ("e2e", .testLongTool(now: now)),
            ("warehouse", .testAgents(now: now)), ("search-copy", .testBackground(now: now)),
            ("ledger", .testError(now: now)),
        ]
        let rows = activities.enumerated().map { number, item in
            var row = overviewRow(
                number, name: item.0, state: .working, lastActivity: now - 60_000 * number)
            row.activity = item.1
            if item.1.state == .error {
                row.state = .error
                row.alert = .red(.error, since: now)
            }
            return row
        }
        let p = try await OverviewParts(rows: rows, size: NSSize(width: 820, height: 640))
        p.model.pulls = PullsWaiting(toReview: 2, failedChecks: 1)
        p.rows.focus()
        p.model.select(.ask(rows[0].sessionId))
        p.model.rowFlash = false
        await p.settle()
        snapshot.check(p.body, named: "overview-requires-attention", background: ground)
    }

    // The recent activity with the events of one session open.
    @Test(.disabled(if: Self.hasHeaderLine))
    func recentActivityMatchesItsSnapshot() async throws {
        let now = TestWallClock().milliseconds
        var row = overviewRow(1, name: "basket", state: .working, lastActivity: now)
        row.activity = .testWorking(now: now)
        let p = try await OverviewParts(rows: [row], size: NSSize(width: 820, height: 340))
        p.source.recent = .test(now: now)
        p.source.apply(rows: [row], error: nil)
        await waitUntil { p.model.top.recent != nil }
        p.rows.focus()
        p.model.select(.recentSession("stock-count"))
        p.model.toggleRecent("stock-count")
        p.model.rowFlash = false
        await p.settle()
        snapshot.check(p.body, named: "overview-recent-activity", background: ground)
    }

    // The Overview Settings panel of overview:1 on the Columns part: the All tab in the picker,
    // its colour chosen, the column rows with Branch on and the kind row locked, and Reset to
    // default on.
    @Test func theOverviewSettingsPanelMatchesItsSnapshot() async throws {
        let p = try await OverviewParts(rows: [], size: NSSize(width: 360, height: 400))
        p.update(.toggleColumn(p.tab.id, .branch))
        let panels = OverviewSettingsPanels(model: p.model, look: p.look)
        let host = try #require(panels.body(for: panel("overview-settings:1")))
        p.body.removeFromSuperview()
        host.frame = p.content.bounds
        p.content.addSubview(host)
        host.layoutSubtreeIfNeeded()
        snapshot.check(host, named: "overview-settings", background: ground)
    }

    // The compare passes a change of 0.05 % of the pixels or less, and records an issue for a
    // larger change, an image of another size and a missing PNG. The stored PNG is in a test
    // folder, so the test needs no fixture. A recording run skips the test: it would record.
    @Test(.disabled(if: ProcessInfo.processInfo.environment[Snapshot.recordVariable] == "1"))
    func aChangedPixelAreaOverTheLimitFails() throws {
        let frame = NSRect(x: 0, y: 0, width: 50, height: 50)
        let base = try #require(Snapshot.image(of: Block(frame: frame), background: .black))
        // 100 by 100 pixels at scale 2: the limit is 10 pixels.
        expectEqual(Snapshot.limit(pixels: base.width * base.height), 10)
        expectEqual(Snapshot.limit(pixels: 1400 * 240), 336)
        expectEqual(Snapshot.differingPixels(base, base), 0)
        let atLimit = Block(frame: frame, pixels: 10)
        let overLimit = Block(frame: frame, pixels: 11)
        let ten = try #require(Snapshot.image(of: atLimit, background: .black))
        let eleven = try #require(Snapshot.image(of: overLimit, background: .black))
        expectEqual(Snapshot.differingPixels(base, ten), 10)
        expectEqual(Snapshot.differingPixels(base, eleven), 11)
        // A shift of the colour that the eye cannot see is no difference, also over 2 of 255 in
        // a channel. A shift that the eye sees is one.
        let faintRed = NSColor(srgbRed: 131 / 255, green: 0.5, blue: 0.5, alpha: 1)
        let visibleRed = NSColor(srgbRed: 150 / 255, green: 0.5, blue: 0.5, alpha: 1)
        let faint = Block(frame: frame, pixels: 60, line: faintRed)
        let visible = Block(frame: frame, pixels: 60, line: visibleRed)
        let faintImage = try #require(Snapshot.image(of: faint, background: .black))
        let visibleImage = try #require(Snapshot.image(of: visible, background: .black))
        expectEqual(Snapshot.differingPixels(base, faintImage), 0)
        expectEqual(Snapshot.differingPixels(base, visibleImage), 60)
        // The PNG form keeps each pixel.
        let png = try #require(Snapshot.png(eleven))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        expectEqual(Snapshot.differingPixels(eleven, decoded), 0)

        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let stored = folder.url.appending(path: "Snapshots")
        try FileManager.default.createDirectory(at: stored, withIntermediateDirectories: true)
        try #require(Snapshot.png(base)).write(to: stored.appending(path: "block.png"))
        let bundle = try #require(Bundle(url: folder.url))
        let check = Snapshot(bundle: bundle, target: "BifrostWindowsTests")
        check.check(Block(frame: frame), named: "block", background: .black)
        check.check(atLimit, named: "block", background: .black)
        withKnownIssue("11 pixels differ: over the limit of 10") {
            check.check(overLimit, named: "block", background: .black)
        }
        withKnownIssue("an image of another size") {
            let other = Block(frame: NSRect(x: 0, y: 0, width: 40, height: 50))
            check.check(other, named: "block", background: .black)
        }
        withKnownIssue("no stored PNG") {
            check.check(Block(frame: frame), named: "missing", background: .black)
        }
    }

    // The image is dark also in a light app, as on a CI runner: the check fixes the appearance.
    @Test func theImageHasTheDarkAppearanceAlsoInALightApp() throws {
        let app = NSApplication.shared
        let old = app.appearance
        defer { app.appearance = old }
        let frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        app.appearance = NSAppearance(named: .aqua)
        let light = try #require(Snapshot.image(of: SystemText(frame: frame), background: .black))
        app.appearance = NSAppearance(named: .darkAqua)
        let dark = try #require(Snapshot.image(of: SystemText(frame: frame), background: .black))
        expectEqual(Snapshot.differingPixels(light, dark), 0)
        // The system text colour of the dark appearance is light.
        expectEqual(Snapshot.pixels(dark).first.map { $0 > 200 }, true)
    }

    // A view in a window that is not SnapshotScaled draws in a SnapshotWindow for the time of
    // the draw, then goes back to its place in its window with its frame.
    @Test func aViewInAnotherWindowDrawsInASnapshotWindowAndGoesBack() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
        window.contentView = content
        let first = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let view = Block(frame: NSRect(x: 5, y: 5, width: 40, height: 40))
        let last = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        for subview in [first, view, last] { content.addSubview(subview) }
        let image = try #require(Snapshot.image(of: view, background: .black))
        #expect(image.width == 80 && image.height == 80)
        #expect(view.window === window && content.subviews == [first, view, last])
        expectEqual(view.frame, NSRect(x: 5, y: 5, width: 40, height: 40))
    }

    // The backing scale of the window decides the scale of the text: SwiftUI text in a window that
    // reports 1, as on the screen of a CI runner, differs from the same text in a SnapshotWindow.
    // So the SnapshotWindow, which reports 2, draws the same text on each screen.
    @Test func theBackingScaleOfTheWindowDecidesTheScaleOfTheText() throws {
        expectEqual(
            SnapshotWindow(
                contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false
            ).backingScaleFactor, 2)
        func image(in window: NSWindow) throws -> CGImage {
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let text = NSHostingView(
                rootView: Text("Open project 0123").font(.system(size: 13))
                    .foregroundStyle(.white))
            text.frame = NSRect(x: 0, y: 0, width: 140, height: 20)
            window.contentView = text
            text.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return try #require(Snapshot.image(of: text, background: .black))
        }
        let frame = NSRect(x: 0, y: 0, width: 140, height: 20)
        let sharp = try image(
            in: SnapshotWindow(
                contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false))
        let soft = try image(
            in: OneXWindow(
                contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false))
        #expect((Snapshot.differingPixels(sharp, soft) ?? 0) > 50)
    }

    // The CIEDE2000 differences of pairs from the test data of Sharma, Wu and Dalal (2005), and
    // the CIELAB colours of black, white and a mid grey of sRGB.
    @Test func theColourDifferenceIsCIEDE2000() {
        typealias Lab = ColourDifference.Lab
        let pairs: [(Lab, Lab, Double)] = [
            (Lab(l: 50, a: 2.6772, b: -79.7751), Lab(l: 50, a: 0, b: -82.7485), 2.0425),
            (Lab(l: 50, a: 0, b: 0), Lab(l: 50, a: -1, b: 2), 2.3669),
            (
                Lab(l: 60.2574, a: -34.0099, b: 36.2677), Lab(l: 60.4626, a: -34.1751, b: 39.4387),
                1.2644
            ),
            (Lab(l: 50, a: 2.49, b: -0.001), Lab(l: 50, a: -2.49, b: 0.0009), 7.1792),
        ]
        for (one, two, expected) in pairs {
            #expect(abs(ColourDifference.deltaE00(one, two) - expected) < 0.0001)
            #expect(abs(ColourDifference.deltaE00(two, one) - expected) < 0.0001)
        }
        let black = ColourDifference.lab(red: 0, green: 0, blue: 0)
        let white = ColourDifference.lab(red: 255, green: 255, blue: 255)
        let grey = ColourDifference.lab(red: 128, green: 128, blue: 128)
        #expect(abs(black.l) < 0.001 && abs(white.l - 100) < 0.01 && abs(grey.l - 53.585) < 0.01)
        #expect(abs(white.a) < 0.01 && abs(white.b) < 0.01)
        expectEqual(ColourDifference.deltaE00(grey, grey), 0)
    }
}

// A grey view with a line of pixels at its top left corner: one pixel high at scale 2, white
// unless the test gives another colour.
@MainActor
private final class Block: NSView {
    private let pixels: Int

    private let line: NSColor

    init(frame: NSRect, pixels: Int = 0, line: NSColor = .white) {
        self.pixels = pixels
        self.line = line
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1).setFill()
        bounds.fill()
        line.setFill()
        NSRect(x: 0, y: bounds.maxY - 0.5, width: CGFloat(pixels) * 0.5, height: 0.5).fill()
    }
}

// A view in the system text colour, which is dark in the light appearance and light in the dark
// one.
@MainActor
private final class SystemText: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textColor.setFill()
        bounds.fill()
    }
}


// A snapshot window that reports the backing scale of a 1x screen, as on a CI runner.
private final class OneXWindow: NSWindow, SnapshotScaled {
    override var backingScaleFactor: CGFloat { 1 }
}
