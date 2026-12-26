import BifrostFoundation
import BifrostTestSupport
import Testing
import UserNotifications

@testable import BifrostSessions

// The system notifier (the section "Notifications" of docs/behaviour/alerts.md): the content of a
// notification, a click and a refusal. The tests give fakes of the calls of the notification
// centre, so no test calls the centre or shows a notification.

private struct AddFailed: Error {}

// The calls of the centre in a test: the answer of the permission, an error of the add, the ID of
// each request that the notifier gave to the add, and the notifications that are there now.
@MainActor
private final class FakeCentre {
    var allowed = true
    var addFails = false
    private(set) var added: [String] = []
    var delivered: Set<String> = []
    // Runs while macOS asks for the permission.
    var whileAsking: @MainActor () -> Void = {}

    var centre: SystemNotifier.Centre {
        SystemNotifier.Centre(
            authorize: { [weak self] in
                self?.whileAsking()
                return self?.allowed ?? false
            },
            add: { [weak self] request in
                self?.added.append(request.identifier)
                if self?.addFails ?? true { throw AddFailed() }
                self?.delivered.insert(request.identifier)
            },
            delivered: { [weak self] in self?.delivered.sorted() ?? [] },
            remove: { [weak self] in self?.delivered.subtract($0) })
    }
}

@MainActor
@Suite("system notifier")
struct SystemNotifierTests {
    @Test func aNotificationIsSilentUnlessItAsksForSound() {
        let silent = SystemNotifier.content(
            AlertNote(title: "t", body: "b", source: .box(sessionId: "s1")))
        expectEqual(silent.title, "t")
        expectEqual(silent.body, "b")
        #expect(silent.sound == nil)
        let loud = SystemNotifier.content(
            AlertNote(title: "t", body: "b", source: .boxSummary, sound: true))
        expectEqual(loud.sound, .default)
    }

    // Somebody who said yes or no before Bifrost had a number is never asked about it.
    @Test func onlyAFirstQuestionAddsTheDockNumber() {
        let (old, new): (UNAuthorizationOptions, UNAuthorizationOptions) = (
            [.alert, .sound], [.alert, .sound, .badge]
        )
        expectEqual(SystemNotifier.options(status: .notDetermined, badge: .notSupported), new)
        expectEqual(SystemNotifier.options(status: .authorized, badge: .notSupported), old)
        expectEqual(SystemNotifier.options(status: .denied, badge: .notSupported), old)
        expectEqual(SystemNotifier.options(status: .authorized, badge: .enabled), new)
        expectEqual(SystemNotifier.options(status: .authorized, badge: .disabled), new)
    }

    // A click runs the action of its notification one time, with its session. A second click on
    // it, and a click on an ID that the notifier does not know, run nothing.
    @Test func aClickRunsTheActionOfItsNotificationOneTime() async throws {
        let fake = FakeCentre()
        let log = Recorder<NotifierEvent>()
        let notifier = SystemNotifier(centre: fake.centre, log: log)
        var clicked: [String?] = []
        notifier.show(
            AlertNote(title: "t", body: "b", source: .box(sessionId: "s1")),
            onClick: { clicked.append($0) },
            onFailed: { Issue.record("The notification was refused.") })
        await notifier.lastShow?.value
        expectEqual(log.values, [.showed(.box(sessionId: "s1"))])
        let id = try #require(fake.added.first)
        notifier.click(id: "another")
        notifier.click(id: id)
        notifier.click(id: id)
        expectEqual(clicked, ["s1"])
    }

    // A session has one notification, which goes once the session needs nobody. The notification
    // of another part stays, and so does the one of a session that still needs the user.
    @Test func aSessionThatGotItsAnswerLosesItsNotification() async {
        let fake = FakeCentre()
        let notifier = SystemNotifier(centre: fake.centre, log: Recorder<NotifierEvent>())
        func show(_ source: AlertNote.Source) async {
            notifier.show(
                AlertNote(title: "t", body: "b", source: source), onClick: { _ in }, onFailed: {})
            await notifier.lastShow?.value
        }
        notifier.needYou(["s1", "s2"], unsure: [])
        await notifier.lastTidy?.value
        for source: AlertNote.Source in [
            .box(sessionId: "s1"), .box(sessionId: "s1"), .box(sessionId: "s2"), .boxSummary,
            .reviews,
        ] { await show(source) }
        #expect(fake.added.count == 5 && fake.delivered.count == 4)
        notifier.needYou(["s2"], unsure: [])
        await notifier.lastTidy?.value
        #expect(fake.delivered.count == 3 && fake.delivered.contains("session:s2"))
        notifier.needYou([], unsure: [])
        await notifier.lastTidy?.value
        expectEqual(fake.delivered.count, 1)
        #expect(!fake.delivered.contains("sessions"))
    }

    // An answer that comes while macOS asks for the permission: nothing shows afterwards.
    @Test func anAnswerDuringTheShowShowsNothing() async {
        let fake = FakeCentre()
        let notifier = SystemNotifier(centre: fake.centre, log: Recorder<NotifierEvent>())
        notifier.needYou(["s1"], unsure: [])
        fake.whileAsking = { notifier.needYou([], unsure: []) }
        notifier.show(
            AlertNote(title: "t", body: "b", source: .box(sessionId: "s1")), onClick: { _ in },
            onFailed: { Issue.record("The notification was refused.") })
        await notifier.lastShow?.value
        #expect(fake.added.isEmpty)
    }

    // After a restart: a new notifier takes away what's over, and a click on what's left finds
    // its session, also when that click started the app, before anybody listens.
    @Test func aNotificationOfAnEarlierRunStillKnowsItsSession() async {
        let fake = FakeCentre()
        fake.delivered = ["session:s1", "session:s2", "session:s3", "sessions", "another"]
        let notifier = SystemNotifier(centre: fake.centre, log: Recorder<NotifierEvent>())
        notifier.click(id: "session:s1")
        var opened: [String] = []
        notifier.onOldClick = { opened.append($0) }
        expectEqual(opened, ["s1"])
        notifier.click(id: "session:s2")
        notifier.click(id: "another")
        expectEqual(opened, ["s1", "s2"])
        // s2 can still wait for an answer, as Bifrost can't tell yet.
        notifier.needYou(["s3"], unsure: ["s2"])
        await notifier.lastTidy?.value
        expectEqual(fake.delivered, ["session:s2", "session:s3", "sessions", "another"])
        notifier.needYou([], unsure: ["s2"])
        await notifier.lastTidy?.value
        expectEqual(fake.delivered, ["session:s2", "another"])
    }

    // A refusal calls onFailed of each notification, and the log gets only the first refusal of
    // the run. A refused permission adds no request.
    @Test func aRefusalCallsOnFailedEachTimeAndLogsOneTime() async {
        let fake = FakeCentre()
        fake.allowed = false
        let log = Recorder<NotifierEvent>()
        let notifier = SystemNotifier(centre: fake.centre, log: log)
        await confirmation("a refusal", expectedCount: 2) { refused in
            for _ in 0..<2 {
                notifier.show(
                    AlertNote(title: "t", body: "b", source: .boxSummary),
                    onClick: { _ in Issue.record("A refused notification got a click.") },
                    onFailed: { refused() })
                await notifier.lastShow?.value
            }
        }
        #expect(fake.added.isEmpty)
        expectEqual(log.values.count, 1)
        guard case .refused = log.values.first else {
            Issue.record("The log has no refusal.")
            return
        }
    }

    // A failed add calls onFailed, and the notification leaves the list of the open
    // notifications, so a later click on it runs nothing.
    @Test func aFailedAddDropsTheClickAction() async throws {
        let fake = FakeCentre()
        fake.addFails = true
        let notifier = SystemNotifier(centre: fake.centre, log: Recorder<NotifierEvent>())
        try await confirmation("a refusal") { refused in
            notifier.show(
                AlertNote(title: "t", body: "b", source: .box(sessionId: "s1")),
                onClick: { _ in Issue.record("A failed notification got a click.") },
                onFailed: { refused() })
            await notifier.lastShow?.value
            notifier.click(id: try #require(fake.added.first))
        }
    }
}
