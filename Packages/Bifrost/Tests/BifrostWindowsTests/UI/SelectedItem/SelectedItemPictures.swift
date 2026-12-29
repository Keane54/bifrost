// Pictures of Selected Item with made-up sessions, to look at beside the design. They're made only
// when BIFROST_PICTURES is 1, and land in .build/pictures.
import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

private func ago(_ minutes: Int) -> Int { now - minutes * 60_000 }

private struct Scene {
    var name: String
    var project: String
    var activity: SessionActivity
    var state = SessionState.needsYou
    var percent: Double
    var history: [SessionEvent] = []
    var hasKeys = false
    var error = false
    var change: (inout SessionRow) -> Void = { _ in }
}

private func history(_ events: [(minutes: Int, SessionEvent.Kind, isAgent: Bool, text: String)])
    -> [SessionEvent]
{
    events.enumerated().map { index, event in
        let agent = SessionAgent(id: "ended\(index)", state: .finished, task: event.text)
        return SessionEvent(
            id: events.count - index, at: ago(event.minutes), kind: event.1,
            agent: event.isAgent ? agent : nil, text: event.isAgent ? nil : event.text)
    }
}

private let question =
    "Somebody can press Retry a day later, when the first key is no longer valid. What should "
    + "happen then?"

@MainActor private let scenes = [
    Scene(
        name: "Refund retries", project: "checkout-api",
        activity: SessionActivity(
            state: .question, since: ago(4),
            request: .questions([SessionQuestion(question, choices: ["Refuse it and say why"])])),
        percent: 74,
        history: history([
            (4, .question, false, question),
            (19, .finished, true, "Find every caller of retryRefund"),
            (30, .finished, false, "The retry now keeps the first key, and the old rows move."),
            (58, .approval, false, "npx prisma migrate dev"),
            (79, .finished, false, "There are three places that make a key."),
        ])
    ) {
        $0.priority = .p1
        $0.alert = .red(.prompt, since: ago(4))
    },
    Scene(
        name: "Courier rates", project: "checkout-api",
        activity: SessionActivity(
            state: .finished, since: ago(12), background: ["npm run dev"],
            lastResponse: "Rates now come from the courier.", respondedAt: ago(12)),
        percent: 41,
        history: history([
            (12, .finished, false, "Rates now come from the courier."),
            (38, .finished, true, "Write the tests for the rates"),
            (52, .failed, true, "Read the courier's old documentation"),
            (70, .finished, false, "The plan has four steps."),
        ])
    ) { $0.alert = .yellow(since: ago(12)) },
    Scene(
        name: "Price import", project: "platform-config",
        activity: SessionActivity(
            state: .working, since: ago(18), lastActivityAt: now,
            tool: ToolRun("Read 2025-12-east.csv", since: ago(1)), background: ["npm run dev"],
            agents: [
                SessionAgent(
                    id: "a", task: "Check the prices of the east region",
                    tool: ToolRun("npm test -- prices", since: ago(1), isCommand: true),
                    lastActivityAt: ago(1), startedAt: ago(6)),
                SessionAgent(
                    id: "b", task: "Compare both price lists",
                    tool: ToolRun("Read 2025-11-east.csv", since: ago(1)), lastActivityAt: ago(1),
                    startedAt: ago(4)),
            ]),
        state: .working, percent: 52,
        history: history([
            (6, .finished, true, "List the products without a price"),
            (21, .finished, false, "The first two files are in, but 40 prices have no product."),
        ])
    ) { $0.priority = .p2 },
    Scene(
        name: "Docs index", project: "warehouse-sync",
        activity: SessionActivity(state: .finished, since: ago(180)), state: .idle, percent: 30),
    Scene(
        name: "Web shop upgrade", project: "storefront",
        activity: SessionActivity(state: .parked, since: ago(2880)), state: .parked, percent: 64),
    // More than the design has: an open agent with the keyboard, an error, and long names.
    Scene(
        name: "Stock count", project: "warehouse-sync", activity: .testAgents(now: now),
        state: .working, percent: 71, history: .test(now: now), hasKeys: true),
    Scene(
        name: "a-session-with-a-very-long-name-that-goes-on-for-a-while",
        project: "a-project-with-a-long-name",
        activity: SessionActivity(state: .finished, since: ago(5)), state: .idle, percent: 88,
        history: .test(now: now), error: true
    ) {
        $0.priority = .p2
        $0.branch = "feat/a-branch-with-a-long-name"
    },
]

@Suite("the pictures of Selected Item", .serialized, .tags(.window))
@MainActor
struct SelectedItemPictures {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        for scene in scenes { try await draw(scene, NSSize(width: 370, height: 560)) }
        // As after a click in the Watchlist.
        try await draw(scenes[0], NSSize(width: 370, height: 560), hasCard: false)
        for size in [(270, 560), (370, 220), (880, 560)] {
            for scene in scenes.suffix(2) {
                try await draw(scene, NSSize(width: size.0, height: size.1))
            }
        }
    }

    private func draw(_ scene: Scene, _ size: NSSize, hasCard: Bool = true) async throws {
        // The send box goes by the registry, so that has a session of the same kind.
        let isPrompt = scene.activity.state == .question
        let isParked = scene.state == .parked
        let entry =
            isParked
            ? Entry.stopped(s1)
            : Entry.running(
                s1, status: isPrompt ? .waiting : .idle,
                waitingFor: isPrompt ? "permission prompt" : nil)
        let h = try await ActionsHarness(
            active: isParked ? [] : [entry], all: isParked ? [entry] : [])
        let source = FakeRowSource()
        h.list.read(from: source)
        var row = SessionRow.test(
            sessionId: s1, shortId: short1, name: scene.name, pid: 10,
            cwd: "/work/\(scene.project)", state: scene.state)
        row.branch = scene.name.lowercased().replacing(" ", with: "-")
        row.startedAt = isParked ? ago(2900) : ago(160)
        row.usage = LiveUsage(
            model: "claude-opus-4-1", contextPercent: scene.percent, costUsd: 1.23)
        row.activity = scene.activity
        scene.change(&row)
        var other = SessionRow.test(sessionId: s2, name: "Old vouchers", cwd: row.cwd)
        if !scene.error { other.cwd = "/work/elsewhere" }
        source.apply(rows: [row, other], error: nil)
        source.history = [s1: scene.history]
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock, now: { Date(timeIntervalSince1970: Double(now) / 1000) })
        let part = SelectedItemPanels(runner: h.runner, overviews: overviews, look: h.look)
        let window = SnapshotBifrostWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let body = try #require(part.body(for: .selectedItem) as? SelectedItemPanel)
        body.frame = NSRect(origin: .zero, size: size)
        window.contentView = body
        h.selection.selectedId = s1
        if hasCard { overviews.showCard(in: .overview(1)) }
        body.layoutSubtreeIfNeeded()
        if scene.hasKeys {
            part.model.toggle(.agent("north"), in: s1)
            body.focusList()
        }
        if scene.error {
            h.runner.messages.sendFailed(h.runner.messages.sendStarts(s1), .noMessages)
        }
        for _ in 0..<3 {
            body.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
        }
        let image = try #require(Snapshot.image(of: body, background: SoftLook.page.nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = scene.name.lowercased().replacing(" ", with: "-").prefix(16)
        let kind = hasCard ? "si" : "si-no-card"
        let file = "\(kind)-\(name)-\(Int(size.width))x\(Int(size.height)).png"
        try Snapshot.png(image)?.write(to: folder.appending(path: file))
    }
}
