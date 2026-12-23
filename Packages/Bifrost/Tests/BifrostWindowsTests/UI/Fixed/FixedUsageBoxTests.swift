// The usage box of the Fixed layout with the real Usage HUD in it, at the size the layout gives it.
// Safety: the account values come from a fake Keychain runner and a fake fetcher, so no test runs
// security, reads the Keychain or reaches the network. The token is fake.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostWindows

// The wall time at the start of each test: Thursday 12 November 2026, 12:00 UTC.
private let start = utcMs(2026, 11, 12, 12)

private struct FakeKeychain: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        ExecResult(
            .exited(0),
            stdout: """
                {"claudeAiOauth":{"accessToken":"fake-access-token-for-tests",\
                "expiresAt":\(start + 86_400_000)}}
                """)
    }
}

// A fetcher that gives the answers in their order, then the last one again.
private final class FakeFetcher: UsageFetcher {
    private let answers: Mutex<[String]>

    init(_ answers: [String]) { self.answers = Mutex(answers) }

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        let body = answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        return UsageResponse(status: 200, body: Data(body.utf8))
    }
}

private func answer(on: Bool, spent: Int) -> String {
    """
    {"five_hour":{"utilization":100,"resets_at":"2026-11-12T14:05:00+00:00"},\
    "seven_day":{"utilization":95,"resets_at":"2026-11-14T13:00:00+00:00"},\
    "extra_usage":{"is_enabled":\(on),"used_credits":\(spent),"monthly_limit":5000,\
    "currency":"USD"}}
    """
}

// What the box shows: extra usage on, extra usage off, which has the longest text without a notice,
// and credits that were used.
private enum Shown: String, CaseIterable {
    case on, off, used

    var answers: [String] {
        switch self {
        case .on: [answer(on: true, spent: 1000)]
        case .off: [answer(on: false, spent: 1000)]
        case .used: [answer(on: true, spent: 1000), answer(on: true, spent: 1234)]
        }
    }
}

@MainActor
private final class BoxFixture {
    let clock = ManualClock()
    let poller: AccountPoller
    let panels: UsageHUDPanels
    let window: NSWindow
    let box: FixedBoxView
    let host: NSView

    // The box after two polls, a minute apart.
    init(_ shown: Shown) async throws {
        UITestApp.prepare()
        let wall: @Sendable () -> Date = { [clock] in
            Date(timeIntervalSince1970: Double(start) / 1000 + clock.now.offset / .seconds(1))
        }
        let poller = AccountPoller(
            runner: FakeKeychain(), fetcher: FakeFetcher(shown.answers), clock: clock, now: wall,
            log: Recorder<AccountUsageEvent>())
        self.poller = poller
        let metrics = CanvasMetrics(interfaceScale: 100)
        panels = UsageHUDPanels(
            usage: { nil }, poller: { poller }, metrics: { metrics }, clock: clock, now: wall,
            zone: .gmt, locale: Locale(identifier: "en_US"), amounts: false, open: { _ in })
        poller.start()
        await poller.pollTask?.value
        clock.advance(by: .seconds(61))
        poller.hudOpened()
        await poller.pollTask?.value
        let frames = FixedLayoutRules.frames(in: size(h: 900, w: 1440), rightShows: true)
        let usage = FixedLayoutRules.boxes(in: try #require(frames.right)).usage
        let bounds = NSRect(x: 0, y: 0, width: usage.w, height: usage.h)
        window = SnapshotWindow(
            contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        box = FixedBoxView(title: FixedTexts.usage, metrics: metrics, transparency: 0)
        box.frame = bounds
        host = try #require(panels.body(for: .usageHud))
        box.content.show(host)
        window.contentView?.addSubview(box)
        await poller.pollTask?.value
        await waitUntil { [box, host] in
            box.layoutSubtreeIfNeeded()
            return host.first(ManageUsageButton.self) != nil
        }
    }

    func close() {
        panels.releaseBody(for: .usageHud)
        poller.stop()
        window.close()
    }
}

extension NSView {
    // The first view of the type below this one, or nil.
    fileprivate func first<Found: NSView>(_ type: Found.Type) -> Found? {
        if let found = self as? Found { return found }
        return subviews.lazy.compactMap { $0.first(type) }.first
    }
}

@MainActor
@Suite("the Fixed layout's usage box", .serialized, .testTimeLimit, .tags(.window))
struct FixedUsageBoxTests {
    // Both limits and the two lines at the foot show without scrolling, also with the longest text.
    @Test(arguments: [Shown.on, .off])
    private func everythingShowsWithoutScrolling(_ shown: Shown) async throws {
        let f = try await BoxFixture(shown)
        defer { f.close() }
        #expect(f.panels.hud.extraUsage.notice == nil)
        #expect(f.panels.hud.content.bars.count == 2)
        #expect(f.host.first(NSScrollView.self) == nil)
    }

    // With credits used it's more than the box holds. The limits stay on top, the whole notice
    // shows under them (it's 33 high), and only the lines after it need a scroll.
    @Test func theLimitsAndTheNoticeShowWhenCreditsWereUsed() async throws {
        let f = try await BoxFixture(.used)
        defer { f.close() }
        #expect(f.panels.hud.extraUsage.notice != nil)
        let scroll = try #require(f.host.first(NSScrollView.self))
        let content = f.box.content
        let frame = content.convert(scroll.bounds, from: scroll)
        #expect(frame.minY > 80)
        #expect(frame.height >= 45)
        #expect(abs(frame.maxY - content.bounds.height) < 1)
    }

    // With BIFROST_PICTURES=1, the box for a person to look at in .build/pictures.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"),
        arguments: Shown.allCases)
    private func pictures(_ shown: Shown) async throws {
        let f = try await BoxFixture(shown)
        defer { f.close() }
        let image = try #require(
            Snapshot.image(of: f.box, background: NSColor(white: 0.05, alpha: 1)))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "usage-fixed-\(shown).png"))
    }
}
