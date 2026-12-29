import AppKit
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// Pictures of an Overview with sessions in it for somebody to look at, in .build/pictures of the
// package. They only run with BIFROST_PICTURES=1, and compare nothing.
@Suite(
    "pictures of the sessions in an Overview", .serialized, .testTimeLimit, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
@MainActor
struct SessionPanesPictures {
    private func canvas(_ actions: [WindowAction], width: Double = 1180) async throws
        -> OverviewCanvas
    {
        let c = try await OverviewCanvas(rows: DemoSessions.busy, parts: [StandInChats()])
        c.model.pulls = PullsWaiting(
            toReview: Set((0..<9).map(String.init)), failedChecks: ["a", "b"])
        let frame = c.open("overview:1")
        c.layout.apply(.setRect(frame, rect(10, 10, width, 780)))
        for action in actions { c.layout.apply(action) }
        await waitUntil { c.list(1)?.input?.rows.count == DemoSessions.busy.count }
        return c
    }

    private func save(_ c: OverviewCanvas, _ name: String) async throws {
        try await Task.sleep(for: .seconds(0.8))
        c.canvas.layoutSubtreeIfNeeded()
        let image = try #require(Snapshot.image(of: c.canvas, background: .black))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    private func chat(_ name: String) throws -> PanelID {
        .chat(try #require(SessionID(DemoSessions.id(name))))
    }

    @Test func besideTheTiles() async throws {
        let (basket, price) = (try chat("Basket totals"), try chat("Price import"))
        let two = try await canvas([.open(price), .open(basket)])
        defer { two.close() }
        try await save(two, "inside-tabs")
        two.layout.apply(.beside(try chat("Card brands")))
        two.layout.apply(.beside(try chat("Refund retries")))
        try await save(two, "inside-beside")
        two.layout.apply(.ownPanel(basket))
        try await save(two, "inside-own")
        // The outline of a drag: beside the tabs, and to the tabs.
        two.canvas.pickUp(price)
        two.layout.dragSession(price, to: LayoutPoint(x: 120, y: 500))
        try await save(two, "inside-drag")
        two.layout.dragSession(try chat("Card brands"), to: LayoutPoint(x: 300, y: 30))
        try await save(two, "inside-drag-tab")
        two.layout.endSessionDrag(cancelled: true)
    }

    // The four forms of the folder tabs, each on its own and with a card.
    @Test func withFolderTabs() async throws {
        let price = try chat("Price import")
        let c = try await canvas([.open(price), .open(try chat("Basket totals"))])
        defer { c.close() }
        for look in TabsPosition.allCases.flatMap({ position in
            TabsSize.allCases.map { OverviewLook(style: .tabs, position: position, size: $0) }
        }) {
            c.model.overviewLook = look
            c.layout.apply(.list(look.list))
            let name = "tabs-\(look.position.rawValue)-\(look.size.rawValue)"
            try await save(c, name)
            c.list(1)?.pick(.heading(.working))
            try await save(c, "\(name)-list")
            c.list(1)?.pick(.spot(.row(DemoSessions.id("Refund retries"))))
            try await save(c, "\(name)-card")
            c.model.closeCard()
        }
        c.layout.apply(.close(price))
        c.layout.apply(.close(try chat("Basket totals")))
        try await save(c, "tabs-alone")
    }

    @Test func underTheTiles() async throws {
        let c = try await canvas(
            [.open(try chat("Price import")), .open(try chat("Basket totals"))], width: 560)
        defer { c.close() }
        try await save(c, "inside-narrow")
    }
}

// Something with the ground of a terminal, and the name of the panel to tell them apart.
@MainActor
private final class StandInChats: PanelBodiesPart {
    private var bodies: [PanelID: NSView] = [:]

    func body(for panel: PanelID) -> NSView? {
        guard panel.kind == .chat else { return nil }
        if let body = bodies[panel] { return body }
        let body = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        body.wantsLayer = true
        body.layer?.backgroundColor = SoftLook.page.cgColor
        let label = NSTextField(labelWithString: "> Carry on with the basket totals")
        label.font = Fonts.ui(12, weight: .regular)
        label.textColor = SoftLook.second.nsColor
        label.frame = NSRect(x: 14, y: 68, width: 320, height: 18)
        label.autoresizingMask = [.minYMargin]
        body.addSubview(label)
        bodies[panel] = body
        return body
    }

    func releaseBody(for panel: PanelID) { bodies[panel] = nil }
}
