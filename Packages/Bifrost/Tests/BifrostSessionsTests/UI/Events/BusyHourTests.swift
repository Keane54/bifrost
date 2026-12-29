import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// A made-up busy hour of the Event log: four sessions with 6,000 tool events between them, and the
// handful of things that really went wrong in it. The names, the pull requests and the failures are
// all invented.

private struct BusyHour {
    static let end = 1_800_000_000_000
    static let sessions = ["login-fix", "invoice-export", "flaky-tests", "docs-tidy"]
    static let rows = sessions.map { SessionRow.test(sessionId: $0, name: $0) }

    static let refresh = LogRecord(
        LogTask(.github, "Checking GitHub"), .warning, fault: .outside,
        "Bifrost couldn't check GitHub.", why: "GitHub didn't answer in time.",
        next: "Retrying automatically.")
    static let approve = LogRecord(
        LogTask(.github, "Approving", about: .pr("paper-street/label-maker#71")), fault: .outside,
        "GitHub didn't take the approval of paper-street/label-maker#71.",
        why: "Your sign-in to GitHub isn't allowed to do that.",
        next: "Sign in again with gh auth login, and give it access to the repository.",
        detail: "GraphQL: Resource not accessible by personal access token (addPullRequestReview)")
    static let push = LogRecord(
        LogTask(.github, "Pushing your changes", about: .pr("paper-street/form-kit#22")),
        fault: .outside, "Bifrost couldn't push your changes to paper-street/form-kit#22.",
        why: "The branch has commits that this Mac doesn't have.",
        detail: "! [rejected] tidy-form -> tidy-form (fetch first)")
    static let save = LogRecord(
        LogTask(.bifrost, "Saving the settings"), fault: .outside,
        "Bifrost couldn't save the settings.", why: "There's no room left on the disk.",
        next: "Make some room, and change the setting again.",
        detail: "write: No space left on device")
    static let module = LogRecord(
        LogTask(.modules, "Running the module", about: .module("team-radar")), fault: .outside,
        "Team Radar stopped unexpectedly.", why: "Stopped unexpectedly with exit code 5.",
        next: "Open its panel to start it again.")

    // What happened in the hour, in its order. The time is in milliseconds from its start.
    @MainActor
    static func play(into model: EventLogModel, at time: (Int) -> Void) {
        let tools = ["Bash", "Read", "Edit", "Grep", "Write", "Task"]
        let (count, hour) = (6000, 3_600_000)
        for number in 0..<count {
            let at = number * (hour / count)
            time(at)
            let session = sessions[number * 7 % sessions.count]
            switch number {
            case 200: model.append([event(.stop, "docs-tidy", at)])
            case 2200:
                model.append([event(.preToolUse, "invoice-export", at, tool: "AskUserQuestion")])
            case 3600:
                model.append([event(.permissionRequest, "flaky-tests", at, tool: "Bash")])
            case 5400: model.append([event(.stop, "invoice-export", at)])
            case 900...906: model.record(refresh)
            case 1000: model.worked(refresh.task)
            case 1800: model.record(save)
            case 1900: model.worked(save.task)
            case 2500: model.record(module)
            case 3300: model.line("Bifrost merged paper-street/form-kit#19.", from: .github)
            case 4100, 4180: model.record(approve)
            case 4700: model.record(push)
            case 5200:
                model.append([event(.stopFailure, session, at, reason: "rate_limit")])
            case 5900...5903: model.record(refresh)
            default: break
            }
            let name: HookEventName = number.isMultiple(of: 2) ? .preToolUse : .postToolUse
            model.append([event(name, session, at, tool: tools[number / 2 % tools.count])])
        }
        time(hour)
    }

    private static func event(
        _ name: HookEventName, _ session: String, _ at: Int, tool: String? = nil,
        reason: String? = nil
    ) -> HookEvent {
        HookEvent(name, session, at: end - 3_600_000 + at, toolName: tool, reason: reason)
    }
}

@MainActor
@Suite("a busy hour in the event log")
struct BusyHourTests {
    // The panel after the hour, in a window that never comes up.
    @MainActor
    private final class Shown {
        let clock = ManualClock()
        let wall = Wall()
        let model: EventLogModel
        let panels: EventLogPanels
        let body: EventLogPanel
        let window: NSWindow

        final class Wall {
            var ms = BusyHour.end
        }

        init() async throws {
            UITestApp.prepare()
            let wall = wall
            model = EventLogModel(
                clock: clock,
                now: { Date(timeIntervalSince1970: Double(wall.ms) / 1000) })
            let source = FakeRowSource()
            let sessions = SessionListModel.reading(source)
            source.apply(rows: BusyHour.rows, error: nil)
            panels = EventLogPanels(
                model: model, sessions: sessions, liveOn: { true },
                metrics: { CanvasMetrics(interfaceScale: 100) })
            panels.links = EventLogLinks(canOpen: { _ in true })
            body = try #require(panels.body(for: .eventLog) as? EventLogPanel)
            body.rows.now = { wall.ms }
            window = SnapshotWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = body
            BusyHour.play(into: model) { wall.ms = BusyHour.end - 3_600_000 + $0 }
            await clock.waitForSleepers(1)
            clock.advance(by: EventBatcher.gap)
            await waitUntil { [body] in body.rows.shown.count == 7 }
            window.layoutIfNeeded()
        }

        isolated deinit { model.stop() }
    }

    // Everything that went wrong in the hour is there, one row each, with 6,000 events around it.
    @Test func whatWentWrongIsEasyToFind() async throws {
        let shown = try await Shown()
        let body = shown.body
        // The newest first: GitHub again, the turn, the push, the approval, the module, the disk,
        // and GitHub the first time.
        expectEqual(
            body.rows.shown.reversed().map(\.run?.count), [4, 1, 1, 2, 1, 1, 7])
        expectEqual(
            body.rows.shown.reversed().map { $0.run?.worked != nil },
            [false, false, false, false, false, true, true])
        body.choose(LogFilter(level: .errors, source: .github))
        expectEqual(body.rows.shown.map(\.record), [BusyHour.approve, BusyHour.push])
        body.choose(LogFilter(level: .everything))
        // 5,000 tool events, what the sessions did, the seven records and the line about the merge.
        expectEqual(body.rows.shown.count, EventLog.max + 12)
        body.choose(LogFilter(level: .everything, about: .session("docs-tidy"), search: "bash"))
        #expect(
            !body.rows.shown.isEmpty
                && body.rows.shown.allSatisfy { $0.sessionId == "docs-tidy" })
    }

    // Somebody who's been away for that hour sees what each session did, the newest first.
    @Test func whatTheSessionsDidIsEasyToFind() async throws {
        let shown = try await Shown()
        shown.body.choose(LogFilter(level: .activity))
        let names = Dictionary(uniqueKeysWithValues: BusyHour.sessions.map { ($0, $0) })
        let rows = shown.body.rows.shown.reversed().map {
            LogView.row($0, names: names, under: .activity)
        }
        expectEqual(
            rows.map { "\($0.session ?? "-"): \($0.text)" },
            [
                "invoice-export: New response", "login-fix: Error, You've reached a usage limit.",
                "flaky-tests: Requires approval, Command", "invoice-export: Question",
                "docs-tidy: New response",
            ])
    }

    // Only the rows that can be seen have a view, however many the log has.
    @Test func aFullLogMakesOnlyTheRowsInView() async throws {
        let shown = try await Shown()
        shown.body.choose(LogFilter(level: .everything))
        shown.window.layoutIfNeeded()
        var made = 0
        shown.body.rows.table.enumerateAvailableRowViews { _, _ in made += 1 }
        #expect(made > 0 && made < 100)
    }

    // With BIFROST_PICTURES=1, what the panel looks like then, in .build/pictures, for a person to
    // look at: each at the panel's first size and at its smallest.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let shown = try await Shown()
        let body = shown.body
        let approval = try #require(body.rows.shown.last { $0.record == BusyHour.approve })
        let sizes = [("first", PanelKind.eventLog.defaultSize), ("smallest", Geometry.minSize)]
        for (name, size) in sizes {
            // The sizes are of the frame, which has its title bar above the panel.
            shown.window.setContentSize(
                NSSize(width: size.w, height: size.h - Geometry.titleHeight))
            body.rows.open(nil)
            body.choose(LogFilter())
            try save(body, "log-\(name)-1-problems")
            body.rows.open(approval.id)
            try save(body, "log-\(name)-2-open")
            body.rows.open(nil)
            body.choose(LogFilter(level: .everything))
            try save(body, "log-\(name)-3-everything")
            body.choose(LogFilter(level: .everything, about: .session("flaky-tests")))
            try save(body, "log-\(name)-4-one-session")
            body.choose(LogFilter(about: .session("docs-tidy")))
            try save(body, "log-\(name)-5-nothing-wrong")
            body.choose(LogFilter(level: .errors, source: .github))
            try save(body, "log-\(name)-6-github-errors")
            body.choose(LogFilter(level: .everything, search: "nowhere"))
            try save(body, "log-\(name)-7-no-match")
            body.choose(LogFilter(level: .activity))
            try save(body, "log-\(name)-8-activity")
        }
    }

    private func save(_ body: EventLogPanel, _ name: String) throws {
        body.window?.layoutIfNeeded()
        let image = try #require(Snapshot.image(of: body, background: ThemeTokens.bg.nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }
}
