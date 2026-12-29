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

private let report = """
    ## What is ready for the spring release

    | Part | State | Left |
    |---|---|---|
    | Refunds that can be retried | Ready | Nothing |
    | Gift cards | Ready, except for the VAT on a card that pays only part of an order | One \
    question for the tax team |
    | Collection points | Tests are running | `e2e/collection-points.spec.ts` |
    | Whole minor units | Merged | Nothing |
    | Nightly export | Blocked | More memory |

    Two things changed since this morning. The export runs out of memory at 1.4 million orders, \
    and the storefront still rounds each line by itself:

    ```ts
    const total = order.lines
      .map((line) => roundToMinorUnits(line.amount * line.quantity, order.currency))
      .reduce((sum, amount) => sum + amount, 0)
    ```

    It should round once, at the end, as the API does since [the change of last \
    week](https://example.com/rounding). What I'd do next:

    1. Merge the retried refunds and the gift cards today.
    2. Give the export *more memory* for tonight.
    3. Move the storefront to **one** place that rounds.
    """

private struct Scene {
    var name: String
    var activity: SessionActivity
    var state = SessionState.idle
    var percent = 34.0
    var tab = SelectedItemTab.response
    var change: (inout SessionRow) -> Void = { _ in }
}

private func activity(
    _ state: SessionActivity.State, _ minutes: Int, tool: ToolRun? = nil,
    request: SessionRequest? = nil, problem: String? = nil, background: [String] = [],
    response: String? = nil, respondedAt: Int? = nil, isCut: Bool = false
) -> SessionActivity {
    SessionActivity(
        state: state, since: ago(minutes), lastActivityAt: ago(minutes), tool: tool,
        request: request, background: background, problem: problem, lastResponse: response,
        respondedAt: respondedAt, isResponseCut: isCut)
}

@MainActor private let scenes = [
    Scene(
        name: "spring-release",
        activity: activity(
            .finished, 5, background: ["npm run dev"], response: report, respondedAt: ago(5),
            isCut: true), state: .needsYou, percent: 82),
    Scene(
        name: "retry-key",
        activity: activity(
            .question, 4,
            request: .questions([
                SessionQuestion(
                    "Somebody can press Retry a day later, when the first key is no longer valid. "
                        + "What should happen then?",
                    choices: [
                        "Refuse it and say why", "Start again with a new key",
                        "Keep keys for a week",
                    ])
            ]),
            response: "A refund now starts with a row of its own, and a second request with the "
                + "same key gets the first answer.\n\nWhat's left is the button in the shop. "
                + "Somebody can press it long after the first try.", respondedAt: ago(37)),
        state: .needsYou, percent: 62) { $0.alert = .red(.prompt, since: ago(4)) },
    Scene(
        name: "gift-cards",
        activity: activity(
            .question, 14,
            request: .questions([
                SessionQuestion("Shall I remove the old check now, or keep both for a week?")
            ]),
            response: "The new voucher check is on the branch, next to the old one. Both give the "
                + "same answer for every order of last month.", respondedAt: ago(14)),
        state: .needsYou, percent: 58),
    Scene(
        name: "old-vouchers",
        activity: activity(
            .question, 14,
            request: .questions([
                SessionQuestion("Shall I remove the old check now, or keep both for a week?")
            ]),
            response: "The new voucher check is on the branch, next to the old one. Both give the "
                + "same answer for every order of last month.", respondedAt: ago(14)),
        state: .needsYou, percent: 58) { $0.isDismissed = true },
    Scene(
        name: "stock-count", activity: .testAgents(now: now), state: .working, percent: 71,
        tab: .activity),
    Scene(
        name: "ledger-fix", activity: .testApproval(now: now, agent: "Check the ledger"),
        state: .needsYou, percent: 71) { $0.alert = .red(.prompt, since: ago(9)) },
    Scene(
        name: "e2e",
        activity: activity(
            .working, 52, tool: ToolRun("npm run e2e", since: ago(34), isCommand: true),
            response: "Done.", respondedAt: ago(60)), state: .working, percent: 83),
    Scene(name: "sitemap", activity: activity(.parked, 2880), state: .parked),
    Scene(name: "price-import", activity: activity(.approval, 1), state: .needsYou, percent: 20) {
        $0.kind = .external
        $0.terminalApp = "Terminal"
    },
    Scene(
        name: "ledger",
        activity: activity(
            .error, 7, problem: "The connection closed before the response was complete.",
            response: "I've started on the archive of the old entries.", respondedAt: ago(40)),
        state: .error),
    Scene(
        name: "a-session-with-a-very-long-name-that-goes-on-for-a-while",
        activity: activity(.finished, 5, response: report, respondedAt: ago(5)),
        state: .needsYou, percent: 82, tab: .info) {
            $0.priority = .p2
            $0.branch = "feat/a-branch-with-a-long-name"
        },
]

@Suite("the pictures of Selected Item", .serialized, .tags(.window))
@MainActor
struct SelectedItemPictures {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let sizes = [(370, 690), (880, 690), (370, 300), (370, 220), (300, 690), (480, 690)]
        for (width, height) in sizes {
            for scene in scenes where ![300, 480].contains(width) || scene.percent > 80 {
                try await draw(scene, NSSize(width: width, height: height))
            }
        }
    }

    private func draw(_ scene: Scene, _ size: NSSize) async throws {
        // The send box goes by the registry, so that has a session of the same kind.
        let isInWords = ["gift-cards", "old-vouchers"].contains(scene.name)
        let isPrompt =
            !isInWords && [.question, .approval].contains(scene.activity.state)
        var entry =
            switch scene.name {
            case "sitemap": Entry.stopped(s1)
            case "price-import": Entry.interactive(s1)
            default:
                Entry.running(
                    s1, status: isPrompt ? .waiting : .idle,
                    waitingFor: isPrompt ? "permission prompt" : nil)
            }
        if isInWords { entry.jobState = .blocked }
        let isParked = scene.state == .parked
        let h = try await ActionsHarness(
            active: isParked ? [] : [entry], all: isParked ? [entry] : [])
        let source = FakeRowSource()
        h.list.read(from: source)
        var row = SessionRow.test(
            sessionId: s1, shortId: short1, name: scene.name, pid: 10, cwd: "/work/web-shop",
            state: scene.state)
        row.branch = scene.name
        row.startedAt = ago(400)
        row.usage = LiveUsage(
            model: "claude-opus-4-1", contextPercent: scene.percent, costUsd: 1.23)
        row.activity = scene.activity
        scene.change(&row)
        source.apply(rows: [row], error: nil)
        if scene.tab == .activity {
            var recent = RecentActivity.test(now: now)
            recent.sessions[0].id = s1
            source.recent = recent
        }
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock, now: { Date(timeIntervalSince1970: Double(now) / 1000) })
        let part = SelectedItemPanels(runner: h.runner, overviews: overviews, look: h.look)
        part.model.tab = scene.tab
        let window = SnapshotBifrostWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let body = try #require(part.body(for: .selectedItem))
        body.frame = NSRect(origin: .zero, size: size)
        window.contentView = body
        h.selection.selectedId = s1
        for _ in 0..<3 {
            body.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
        }
        let image = try #require(Snapshot.image(of: body, background: SoftLook.page.nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "si-\(scene.name.prefix(14))-\(Int(size.width))x\(Int(size.height)).png"
        try Snapshot.png(image)?.write(to: folder.appending(path: name))
    }
}
