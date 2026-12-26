// The Usage HUD panel (docs/behaviour/usage.md, "The Usage HUD"). Safety: the account values come
// from a fake Keychain runner and a fake fetcher, so no test runs security, reads the Keychain or
// reaches the network. The token is fake.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

// The wall time at the start of each test: Thursday 12 November 2026, 12:00 UTC.
private let start = utcMs(2026, 11, 12, 12)
private let session = "a1b2c3d4-1111-4111-8111-111111111111"

// A login that ends one day after the start.
private let keychain = ExecResult(
    .exited(0),
    stdout: """
        {"claudeAiOauth":{"accessToken":"fake-access-token-for-tests",\
        "expiresAt":\(start + 86_400_000)}}

        """)

// The account answers: both windows, or the 7-day window only.
private let bothWindows = Data(
    """
    {"five_hour":{"utilization":10,"resets_at":"2026-11-12T13:00:00+00:00"},\
    "seven_day":{"utilization":95,"resets_at":"2026-11-14T13:00:00+00:00"}}
    """.utf8)
private let sevenDayOnly = Data(
    """
    {"seven_day":{"utilization":30,"resets_at":"2026-11-14T13:00:00+00:00"}}
    """.utf8)

// A Keychain read that always gives the login.
private struct FakeKeychain: CommandRunner {
    func run(_ command: Command) async -> ExecResult { keychain }
}

// An answer with this spend of extra usage credits, out of the limit.
private func spent(
    _ credits: Int, of limit: Int = 5000, _ currency: String = "USD", on: Bool = true
) -> Data {
    Data(
        """
        {"five_hour":{"utilization":100,"resets_at":"2026-11-12T13:00:00+00:00"},\
        "seven_day":{"utilization":95,"resets_at":"2026-11-14T13:00:00+00:00"},\
        "extra_usage":{"is_enabled":\(on),"used_credits":\(credits),"monthly_limit":\(limit),\
        "currency":"\(currency)"}}
        """.utf8)
}

// A fetcher that gives the answers in their order, then the last one again, and counts the
// fetches. An answer that's nil is a request that failed. It records no token.
private final class FakeFetcher: UsageFetcher {
    private let bodies: [Data?]
    private let count = Mutex(0)

    init(_ bodies: [Data?]) { self.bodies = bodies }

    var fetches: Int { count.withLock { $0 } }

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        let index = count.withLock { count in
            count += 1
            return count - 1
        }
        return bodies[min(index, bodies.count - 1)].map { UsageResponse(status: 200, body: $0) }
    }
}

// The first Manage usage link below the view, or nil.
@MainActor
private func manageLink(in view: NSView) -> ManageUsageButton? {
    if let link = view as? ManageUsageButton { return link }
    return view.subviews.lazy.compactMap { manageLink(in: $0) }.first
}

// The labels, titles and texts of the accessibility elements below the view. SwiftUI's elements
// answer the calls without declaring the protocol, so the walk asks each one as AnyObject.
@MainActor
private func labels(in view: NSView) -> [String] {
    var found: [String] = []
    var next: [AnyObject] = [view]
    while let item = next.popLast() {
        let value: Any? = item.accessibilityValue?() ?? nil
        let title = item.accessibilityTitle?() ?? nil
        found += [item.accessibilityLabel?() ?? nil, title, value as? String].compactMap(\.self)
        next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
    }
    return found
}

extension NSView {
    // The frame of the view in the coordinates of the other one, from its top.
    fileprivate func frame(in other: NSView) -> NSRect {
        let frame = other.convert(bounds, from: self)
        guard !other.isFlipped else { return frame }
        return NSRect(
            x: frame.minX, y: other.bounds.height - frame.maxY, width: frame.width,
            height: frame.height)
    }
}

// What a click on a usage notification asked of the shell.
private enum ShellCall: Equatable {
    case showWindow
    case open(PanelID)
}

// What the pictures show: a rise with long amounts in three currencies, an answer with no amount,
// extra usage that's off, credits that were just used, and values that a failed refresh left old,
// next to a session's, with extra usage on and off.
private enum Shown: String, CaseIterable {
    case dollars, pounds, euros, noAmount, off, used, old, session

    // The account values are too old by then, so the session's take over.
    var isOld: Bool { self == .old || self == .session }

    var region: String { self == .euros ? "de_DE" : "en_GB" }

    var answers: [Data?] {
        switch self {
        case .dollars: [spent(1_200_000, of: 5_000_000), spent(1_234_567, of: 5_000_000)]
        case .pounds:
            [spent(1_200_000, of: 5_000_000, "GBP"), spent(1_234_567, of: 5_000_000, "GBP")]
        case .euros:
            [spent(1_200_000, of: 5_000_000, "EUR"), spent(1_234_567, of: 5_000_000, "EUR")]
        case .noAmount: [onWithNoAmount]
        case .off: [spent(0, on: false)]
        case .used: [spent(1000, "GBP"), spent(1240, "GBP")]
        case .old: [spent(1000), spent(1234), nil]
        case .session: [spent(0, on: false), spent(0, on: false), nil]
        }
    }
}

// Extra usage is on, but the answer doesn't say what was spent.
private let onWithNoAmount = Data(
    """
    {"five_hour":{"utilization":100,"resets_at":"2026-11-12T13:00:00+00:00"},\
    "seven_day":{"utilization":95,"resets_at":"2026-11-14T13:00:00+00:00"},\
    "extra_usage":{"is_enabled":true}}
    """.utf8)

// The body of the panel when it first opens: its frame without the title bar and the border.
private let firstBody = NSSize(
    width: PanelKind.usageHud.defaultSize.w - 2,
    height: PanelKind.usageHud.defaultSize.h - Geometry.titleHeight - 2)

// The HUD of a test: a real registry service that is not started, a real account poller with the
// fakes, and a window that is never ordered front. The frame view stands in for a frame of the
// canvas: the canvas puts the body of the active panel in it, removes the body when another tab
// becomes active, and hides the frame while it is minimised.
@MainActor
private final class HUDFixture {
    let clock = ManualClock()
    let fetcher: FakeFetcher
    let poller: AccountPoller
    let registry: RegistryService
    let panels: UsageHUDPanels
    let opened = Recorder<URL>()
    let window: NSWindow
    let frame = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))

    convenience init(answer: Data = bothWindows) {
        self.init(answers: [answer])
    }

    init(
        answers: [Data?], locale: Locale = Locale(identifier: "en_US"), name: String = ""
    ) {
        UITestApp.prepare()
        let wall: @Sendable () -> Date = { [clock] in
            Date(timeIntervalSince1970: Double(start) / 1000 + clock.now.offset / .seconds(1))
        }
        fetcher = FakeFetcher(answers)
        poller = AccountPoller(
            runner: FakeKeychain(), fetcher: fetcher, clock: clock, now: wall,
            log: Recorder<AccountUsageEvent>())
        // The registry keeps the rate limits of a session with a row only, and only when a window
        // resets between its time and 8 days after it. The row of the session comes first, at the
        // start time, so each window of the tests is in range.
        var rows = SessionRegistry(store: RegistryStore(), escalation: .seconds(600))
        rows.applyAgents([bg(id: nil, name: name, sessionId: session)], sampledAt: start)
        let registry = RegistryService(
            registry: rows,
            deps: FixedRegistryDeps(active: []), clock: ManualClock(),
            log: Recorder<SessionsLogEvent>())
        self.registry = registry
        let poller = poller
        panels = UsageHUDPanels(
            usage: { registry.usage }, poller: { poller },
            metrics: { CanvasMetrics(interfaceScale: 100) }, clock: clock, now: wall, zone: .gmt,
            locale: locale,
            open: { [opened] in opened.record($0) })
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(frame)
    }

    var hud: UsageHUD { panels.hud }

    // The body of the HUD, made on the first call.
    func body() throws -> UsageHUDHost {
        try #require(panels.body(for: .usageHud) as? UsageHUDHost)
    }

    // Start the poller and wait for the end of its first poll.
    func startPoller() async {
        poller.start()
        await poller.pollTask?.value
    }

    // Wait for the end of a poll that runs.
    func pollEnded() async {
        await poller.pollTask?.value
    }

    // Start the poller, then poll again a minute later, so a higher spend is a rise.
    func showRise() async throws {
        _ = try body()
        await startPoller()
        clock.advance(by: .seconds(61))
        poller.hudOpened()
        await pollEnded()
        await nextTick()
    }

    // The body in the frame at a size in points.
    func show(_ size: NSSize) throws -> UsageHUDHost {
        let host = try body()
        window.setContentSize(size)
        frame.setFrameSize(size)
        frame.addSubview(host)
        host.frame = frame.bounds
        return host
    }

    // Wait until the host has laid out the link, and give it.
    func link(in host: UsageHUDHost) async throws -> ManageUsageButton {
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return manageLink(in: host) != nil
        }
        return try #require(manageLink(in: host))
    }

    // Move the clock to the next tick of the HUD, and wait for the end of the tick.
    func nextTick() async {
        let tick = hud.timerTask
        clock.advance(by: UsageHUD.tick)
        await tick?.value
    }

    // A usage line of the session with these windows, at the time of now.
    func pushSession(fiveHour: RateWindow?, sevenDay: RateWindow?) {
        let at = start + Int(clock.now.offset / .milliseconds(1))
        let limits = RateLimits(fiveHour: fiveHour, sevenDay: sevenDay)
        registry.pushLive(.usage(sessionId: session, at: at, LiveUsage(rateLimits: limits)))
    }

    func close() {
        panels.releaseBody(for: .usageHud)
        poller.stop()
        registry.stop()
        window.close()
    }
}

@MainActor
@Suite("Usage HUD panel", .serialized, .testTimeLimit, .tags(.window))
struct UsageHUDPanelTests {
    // The bars and the source come from UsageView.of with the values of now: the session
    // snapshot of the registry, then the account values of the poller. The time of the bars moves
    // each 30 s, and each new time and each new value reaches the view through Observation.
    @Test func theHUDShowsTheBarsAndTheSource() async throws {
        let f = HUDFixture()
        defer { f.close() }
        let host = try f.body()
        #expect(try f.body() === host)
        #expect(f.panels.body(for: .eventLog) == nil)
        #expect(host.rootView.hud === f.hud)
        // No source yet.
        expectEqual(f.hud.content.bars.map(\.label), ["5-hour limit", "7-day limit"])
        expectEqual(f.hud.content.bars.map(\.percentText), ["-", "-"])
        expectEqual(f.hud.content.bars.map(\.detail), ["No data", "No data"])
        expectEqual(f.hud.content.source.sentence, "No usage data yet.")
        // The usage line of a session. Above 70 % is raised, and 90 % and more is high.
        let changes = Mutex(0)
        withObservationTracking { _ = f.hud.content } onChange: { changes.withLock { $0 += 1 } }
        f.pushSession(
            fiveHour: RateWindow(usedPercent: 42.4, resetsAt: start + 7_500_000),
            sevenDay: RateWindow(usedPercent: 91, resetsAt: start + 176_400_000))
        expectEqual(changes.withLock { $0 }, 1)
        var bars = f.hud.content.bars
        expectEqual(bars.map(\.percentText), ["42%", "91%"])
        expectEqual(bars.map(\.fill), [0.42, 0.91])
        expectEqual(bars.map(\.level), [.normal, .high])
        expectEqual(bars.map(\.colour), [ThemeTokens.usage, ThemeTokens.usageHigh])
        expectEqual(
            bars.map(\.detail),
            [
                "Resets in 2 h 05 min (14:05)", "Resets in 2 d 1 h (Sat 13:00)",
            ])
        expectEqual(f.hud.content.source.sentence, "From a1b2c3d4, 0 s ago.")
        // The time moves each 30 s.
        withObservationTracking { _ = f.hud.content } onChange: { changes.withLock { $0 += 1 } }
        await f.nextTick()
        expectEqual(changes.withLock { $0 }, 2)
        expectEqual(f.hud.content.source.sentence, "From a1b2c3d4, 30 s ago.")
        await f.nextTick()
        expectEqual(f.hud.content.source.sentence, "From a1b2c3d4, 1 min ago.")
        // The account values win over the session values.
        await f.startPoller()
        bars = f.hud.content.bars
        expectEqual(bars.map(\.percentText), ["10%", "95%"])
        expectEqual(bars.map(\.level), [.normal, .high])
        expectEqual(f.hud.content.source.sentence, "From your Anthropic account, updated 0 s ago.")
        // The HUD lays out in a frame. A released body stops the time, and a new body is a new
        // host.
        f.frame.addSubview(host)
        host.frame = f.frame.bounds
        host.layoutSubtreeIfNeeded()
        f.panels.releaseBody(for: .usageHud)
        #expect(f.hud.timerTask == nil)
        #expect(try f.body() !== host)
        #expect(f.hud.timerTask != nil)
    }

    // A source with a 7-day window and no 5-hour window shows only the 7-day bar: the session
    // values and the account values.
    @Test func aPlanWithNoFiveHourWindowShowsOnlyTheSevenDayBar() async throws {
        let f = HUDFixture(answer: sevenDayOnly)
        defer { f.close() }
        _ = try f.body()
        f.pushSession(
            fiveHour: nil, sevenDay: RateWindow(usedPercent: 12, resetsAt: start + 176_400_000))
        expectEqual(f.hud.content.bars.map(\.label), ["7-day limit"])
        expectEqual(f.hud.content.bars.map(\.percentText), ["12%"])
        expectEqual(f.hud.content.source.sentence, "From a1b2c3d4, 0 s ago.")
        await f.startPoller()
        expectEqual(f.hud.content.bars.map(\.label), ["7-day limit"])
        expectEqual(f.hud.content.bars.map(\.percentText), ["30%"])
        expectEqual(f.hud.content.source.sentence, "From your Anthropic account, updated 0 s ago.")
    }

    // The first answer shows the spend with no notice, and a higher one after it brings the notice.
    // Manage usage can take the keyboard focus, though the host can't, and a press opens the
    // provider's page. A test opens no browser.
    @Test func theHUDShowsTheSpendAndTheNoticeOfARise() async throws {
        let f = HUDFixture(answers: [spent(1000), spent(1234)])
        defer { f.close() }
        let host = try f.body()
        expectEqual(f.hud.extraUsage, ExtraUsageView(value: "-", detail: "Unavailable"))
        await f.startPoller()
        expectEqual(
            f.hud.extraUsage,
            ExtraUsageView(
                value: "$10.00 of $50.00", detail: "$40.00 left this billing period"))
        f.clock.advance(by: .seconds(61))
        f.poller.hudOpened()
        await f.pollEnded()
        expectEqual(f.hud.extraUsage.notice, "Extra credits used since 12:00")
        expectEqual(f.hud.extraUsage.value, "$12.34 of $50.00")
        f.frame.addSubview(host)
        host.frame = f.frame.bounds
        let link = try await f.link(in: host)
        #expect(!host.acceptsFirstResponder)
        #expect(link.acceptsFirstResponder)
        #expect(f.window.makeFirstResponder(link))
        #expect(f.window.firstResponder === link)
        link.performClick(nil)
        expectEqual(f.opened.values.map(\.absoluteString), ["https://claude.ai/settings/usage"])
    }

    // In a frame that's too low for everything the strip and the limits stay on top and only the
    // rest scrolls. In the lowest one of the canvas that would leave the notice no room, so all but
    // the strip scrolls. The sizes are those of the body, inside the border and under the title
    // bar.
    @Test(arguments: [(198.0, 90.0, false), (358.0, 200.0, true)])
    func theStripAndTheLimitsStayOnTopWhileTheRestScrolls(
        width: Double, height: Double, limitsStay: Bool
    ) async throws {
        let f = HUDFixture(answers: [spent(1000), spent(1234)])
        defer { f.close() }
        try await f.showRise()
        let host = try f.show(NSSize(width: width, height: height))
        let scroll = try #require(try await f.link(in: host).enclosingScrollView)
        let top = scroll.frame(in: host).minY
        #expect(top > 20)
        expectEqual((top > 100), limitsStay)
    }

    // At its first size the panel shows everything after a rise, with no scrolling.
    @Test func theFirstSizeShowsTheNoticeAndExtraUsage() async throws {
        let f = HUDFixture(answers: [spent(1000), spent(1234)])
        defer { f.close() }
        try await f.showRise()
        let host = try f.show(firstBody)
        let link = try await f.link(in: host)
        #expect(f.hud.extraUsage.notice != nil)
        #expect(link.enclosingScrollView == nil)
    }

    // Only the detail wraps in a narrow frame, so the link has the same size there and ends at the
    // same distance from the edge.
    @Test func aNarrowFrameKeepsTheLinkWhole() async throws {
        let f = HUDFixture(answers: [spent(1000), spent(1234)])
        defer { f.close() }
        try await f.showRise()
        let wide = try f.show(NSSize(width: 420, height: 400))
        let whole = try await f.link(in: wide).frame(in: wide)
        let narrow = try f.show(NSSize(width: 198, height: 400))
        let link = try await f.link(in: narrow).frame(in: narrow)
        expectEqual(link.size, whole.size)
        #expect(abs((198 - link.maxX) - (420 - whole.maxX)) < 1)
    }

    // A long name is cut, so the age looks the same as beside a short one.
    @Test func aLongSessionNameNeverPushesTheAgeOut() async throws {
        func strip(_ name: String) throws -> (name: [UInt8], age: [UInt8]) {
            let f = HUDFixture(answers: [bothWindows], name: name)
            defer { f.close() }
            f.pushSession(
                fiveHour: RateWindow(usedPercent: 42, resetsAt: start + 7_500_000), sevenDay: nil)
            expectEqual(f.hud.content.source.name, "From \(name)")
            let host = try f.show(NSSize(width: 260, height: 260))
            let image = try #require(Snapshot.image(of: host, background: .black))
            func part(_ x: Int, _ width: Int) throws -> [UInt8] {
                let part = CGRect(x: x * 2, y: 0, width: width * 2, height: 28 * 2)
                return Snapshot.pixels(try #require(image.cropping(to: part)))
            }
            return (try part(0, 180), try part(190, 70))
        }
        let short = try strip("storefront")
        let long = try strip("storefront-checkout-with-a-name-that-goes-on")
        #expect(short.name != long.name)
        expectEqual(short.age, long.age)
        #expect(Set(short.age).count > 8)
    }

    // VoiceOver reads the strip as one sentence, and extra usage as one element beside its link.
    @Test func voiceOverReadsTheStripAndExtraUsageWhole() async throws {
        let f = HUDFixture(answers: [spent(1000)])
        defer { f.close() }
        await f.startPoller()
        let host = NSHostingView(
            rootView: UsageHUDPanel(hud: f.hud).environment(\.accessibilityEnabled, true))
        f.frame.setFrameSize(firstBody)
        f.frame.addSubview(host)
        host.frame = f.frame.bounds
        let source = "From your Anthropic account, updated 0 s ago."
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return manageLink(in: host) != nil && labels(in: host).contains(source)
        }
        let labels = labels(in: host)
        expectEqual(labels.filter { $0.contains("Anthropic account") }, [source])
        #expect(!labels.contains("0 s ago"))
        let extra = "Extra usage, $10.00 of $50.00, $40.00 left this billing period"
        expectEqual(labels.filter { $0.contains("left this billing period") }, [extra])
        #expect(labels.contains("Manage usage"))
    }

    // With BIFROST_PICTURES=1, the body of the panel in its smallest, its first and a very large
    // frame, and at two ordinary widths, for a person to look at in .build/pictures.
    // FixedUsageBoxTests has the Fixed layout's.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"),
        arguments: Shown.allCases)
    private func pictures(_ shown: Shown) async throws {
        let first = (Int(firstBody.width), Int(firstBody.height))
        let sizes = [(198, 90), (198, 290), (260, 280), (420, 280), first, (1598, 970)]
        for (width, height) in sizes {
            for end in [false, true] where !end || height < 280 {
                let f = HUDFixture(
                    answers: shown.answers, locale: Locale(identifier: shown.region),
                    name: "storefront")
                defer { f.close() }
                try await f.showRise()
                if shown.isOld {
                    for _ in 0..<4 {
                        let timer = f.poller.timerTask
                        f.clock.advance(by: AccountPoller.interval)
                        await timer?.value
                        await f.pollEnded()
                    }
                    f.pushSession(
                        fiveHour: RateWindow(usedPercent: 88, resetsAt: start + 7_500_000),
                        sevenDay: RateWindow(usedPercent: 91, resetsAt: start + 176_400_000))
                    await f.nextTick()
                }
                let host = try f.show(NSSize(width: width, height: height))
                let link = try await f.link(in: host)
                if end {
                    guard let scroll = link.enclosingScrollView else { continue }
                    let content = try #require(scroll.documentView)
                    content.scroll(NSPoint(x: 0, y: content.isFlipped ? content.frame.maxY : 0))
                    host.layoutSubtreeIfNeeded()
                }
                let image = try #require(
                    Snapshot.image(of: host, background: Look.sideBar.nsColor))
                let folder = try Repo.root().appending(path: ".build/pictures")
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
                let name = "usage-\(shown)-\(width)x\(height)\(end ? "-end" : "").png"
                try Snapshot.png(image)?.write(to: folder.appending(path: name))
            }
        }
    }

    // The HUD asks the poller for a poll when it comes into a window in a frame that shows. A body
    // that is in no window yet asks nothing. The host never takes the focus.
    @Test func theHUDAsksForAPollWhenItShows() async throws {
        let f = HUDFixture()
        defer { f.close() }
        await f.startPoller()
        expectEqual(f.fetcher.fetches, 1)
        // More than a minute after the first poll, so the poller polls when the HUD asks.
        f.clock.advance(by: .seconds(61))
        let host = try f.body()
        #expect(f.poller.pollTask == nil)
        f.frame.addSubview(host)
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 2)
        #expect(!host.acceptsFirstResponder)
        #expect(!host.canBecomeKeyView)
        _ = f.window.makeFirstResponder(host)
        #expect(f.window.firstResponder !== host)
    }

    // The HUD asks again each time it becomes visible: its minimised frame comes back from the
    // side bar, or its tab becomes the active tab again. A body in a hidden frame asks nothing.
    @Test func theHUDAsksAgainWhenItBecomesVisible() async throws {
        let f = HUDFixture()
        defer { f.close() }
        await f.startPoller()
        // The frame of the HUD is minimised at the start.
        f.frame.isHidden = true
        f.clock.advance(by: .seconds(61))
        let host = try f.body()
        f.frame.addSubview(host)
        #expect(f.poller.pollTask == nil)
        // The frame comes back from the side bar.
        f.frame.isHidden = false
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 2)
        // Another tab of the frame becomes active, then the tab of the HUD again.
        f.clock.advance(by: .seconds(61))
        host.removeFromSuperview()
        #expect(f.poller.pollTask == nil)
        f.frame.addSubview(host)
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 3)
    }

    // A click on a usage notification shows the window, then opens the Usage HUD. The canvas then
    // shows its body in a frame, so the HUD asks for a poll.
    @Test func aClickOnAUsageNotificationOpensTheUsageHud() async throws {
        let f = HUDFixture()
        defer { f.close() }
        await f.startPoller()
        f.clock.advance(by: .seconds(61))
        let calls = Recorder<ShellCall>()
        f.panels.showWindow = { calls.record(.showWindow) }
        f.panels.openPanel = { [weak f] panel in
            calls.record(.open(panel))
            if let f, let body = f.panels.body(for: panel) { f.frame.addSubview(body) }
        }
        f.panels.notificationClicked()
        expectEqual(calls.values, [.showWindow, .open(.usageHud)])
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 2)
    }

    // A new answer of the poller reaches the view through Observation, also with no change of
    // the session values or of the time.
    @Test func newAccountValuesReachTheViewThroughObservation() async throws {
        let f = HUDFixture()
        defer { f.close() }
        _ = try f.body()
        let changes = Mutex(0)
        withObservationTracking { _ = f.hud.content } onChange: { changes.withLock { $0 += 1 } }
        await f.startPoller()
        expectEqual(changes.withLock { $0 }, 1)
        expectEqual(f.hud.content.bars.map(\.percentText), ["10%", "95%"])
    }

    // With no poller (a test home, or before the start of the services), the HUD shows the
    // session values, and a show asks nothing.
    @Test func withNoPollerTheHUDShowsTheSessionValues() throws {
        let f = HUDFixture()
        defer { f.close() }
        let registry = f.registry
        let panels = UsageHUDPanels(
            usage: { registry.usage }, poller: { nil },
            metrics: { CanvasMetrics(interfaceScale: 100) }, clock: f.clock,
            now: { Date(timeIntervalSince1970: Double(start) / 1000) }, zone: .gmt)
        let host = try #require(panels.body(for: .usageHud) as? UsageHUDHost)
        defer { panels.releaseBody(for: .usageHud) }
        expectEqual(panels.hud.content.source.sentence, "No usage data yet.")
        f.pushSession(
            fiveHour: RateWindow(usedPercent: 42, resetsAt: start + 7_500_000),
            sevenDay: RateWindow(usedPercent: 12, resetsAt: start + 176_400_000))
        expectEqual(panels.hud.content.bars.map(\.percentText), ["42%", "12%"])
        f.frame.addSubview(host)
        panels.windowShown()
        #expect(f.poller.pollTask == nil)
    }

    // The views of a closed window stay in it, so a HUD in a frame gets no new move into a window
    // when the window shows again. The show of the window asks for a poll. A HUD in a hidden frame
    // and a HUD with no body ask nothing.
    @Test func aShowOfTheWindowAsksForAPoll() async throws {
        let f = HUDFixture()
        defer { f.close() }
        await f.startPoller()
        f.clock.advance(by: .seconds(61))
        f.panels.windowShown()
        #expect(f.poller.pollTask == nil)
        let host = try f.body()
        f.frame.isHidden = true
        f.frame.addSubview(host)
        f.panels.windowShown()
        #expect(f.poller.pollTask == nil)
        f.frame.isHidden = false
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 2)
        f.clock.advance(by: .seconds(61))
        f.panels.windowShown()
        await f.pollEnded()
        expectEqual(f.fetcher.fetches, 3)
    }
}
