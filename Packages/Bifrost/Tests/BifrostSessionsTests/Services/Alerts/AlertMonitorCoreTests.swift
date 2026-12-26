import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

// The core of the alert monitor (the sections "Notifications" and "The alert sound" of
// docs/behaviour/alerts.md): the notifications and the sounds of the new boxes of each update.

private let a = "aaaaaaaa-0000-4000-8000-000000000001"

// The core with the inputs of an update, and each notification and sound so far. A sound records
// the time of the update that played it.
private struct Monitor {
    var core = AlertMonitorCore()
    var now = Duration.zero
    var notifications = true
    var redBoxSound = true
    var focused = false
    var notes: [AlertNote] = []
    var sounds: [Duration] = []

    mutating func update(_ rows: [SessionRow]) {
        core.update(
            rows, now: now, notifications: notifications, redBoxSound: redBoxSound,
            focused: focused)
        for effect in core.takeEffects() {
            switch effect {
            case .notify(let note): notes.append(note)
            case .playSound: sounds.append(now)
            }
        }
    }
}

private func note(_ title: String, _ body: String, _ sessionId: String?) -> AlertNote {
    let source = sessionId.map { AlertNote.Source.box(sessionId: $0) } ?? .boxSummary
    return AlertNote(title: title, body: body, source: source)
}

@Suite("alert monitor core")
struct AlertMonitorCoreTests {
    @Test func theFirstUpdateRecordsTheBoxesAndGivesNoAlert() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        #expect(monitor.notes.isEmpty)
        #expect(monitor.sounds.isEmpty)
    }

    @Test func aNewYellowBoxGivesANotificationWhenTheWindowIsNotFocused() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none, name: "bifrost-test-a")])
        monitor.update([alertRow(a, .yellow(since: 1000), name: "bifrost-test-a")])
        expectEqual(monitor.notes, [note("bifrost-test-a", "Finished", a)])
        #expect(monitor.sounds.isEmpty)
    }

    // A notification of a box is silent, and its source is the box: the alert sound is the sound
    // of a box.
    @Test func aBoxNotificationIsSilentAndHasNoLabel() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        expectEqual(monitor.notes.map(\.sound), [false])
        expectEqual(monitor.notes.map(\.source), [.box(sessionId: a)])
    }

    @Test func noNotificationWhenTheWindowIsFocusedOrTheSettingIsOff() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.focused = true
        monitor.update([alertRow(a, .yellow(since: 1000))])
        #expect(monitor.notes.isEmpty)
        monitor.focused = false
        monitor.notifications = false
        monitor.update([alertRow(a, .yellow(since: 2000))])
        #expect(monitor.notes.isEmpty)
    }

    @Test func aNewRedBoxPlaysTheSoundOneTimeAlsoWhenTheWindowIsFocused() {
        var monitor = Monitor()
        monitor.focused = true
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        expectEqual(monitor.sounds, [.zero])
        #expect(monitor.notes.isEmpty)
        monitor.now = .seconds(10)
        monitor.redBoxSound = false
        monitor.update([alertRow(a, .red(.prompt, since: 2000), state: .working)])
        monitor.update([alertRow(a, .red(.prompt, since: 3000))])
        expectEqual(monitor.sounds, [.zero])
    }

    @Test func anEscalatedBoxAtTheStartPlaysNoSoundAndAfterAStartPlaysOne() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .none, state: .working)])
        monitor.update([alertRow(a, .red(.escalated, since: 601_000))])
        expectEqual(monitor.notes.map(\.body), ["Requires attention"])
        expectEqual(monitor.sounds.count, 1)
    }

    @Test func theSameBoxInTheNextUpdateGivesNoAlert() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        monitor.now = .seconds(5)
        monitor.update([alertRow(a, .red(.prompt, since: 1000), lastActivity: 99)])
        expectEqual(monitor.notes.count, 1)
        expectEqual(monitor.sounds, [.zero])
    }

    @Test func aBoxThatClearsAndComesBackIsTheSameRequirement() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .yellow(since: 1000))])
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .yellow(since: 1000))])
        expectEqual(monitor.notes.count, 1)
    }

    // A prompt with 3 pages: the time of the red box changes, and the box clears and returns.
    @Test func aPromptWith3PagesGivesOneNotificationAndOneSound() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        monitor.now = .seconds(10)
        monitor.update([alertRow(a, .red(.prompt, since: 2000))])
        monitor.now = .seconds(20)
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 3000))])
        expectEqual(monitor.notes.count, 1)
        expectEqual(monitor.sounds, [.zero])
    }

    @Test func workBetweenTwoPromptsGivesTwoNotificationsAndTwoSounds() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        monitor.now = .seconds(10)
        monitor.update([alertRow(a, .none, state: .working)])
        monitor.update([alertRow(a, .red(.prompt, since: 2000))])
        expectEqual(monitor.notes.count, 2)
        expectEqual(monitor.sounds, [.zero, .seconds(10)])
    }

    // A busy sample of the registry between two updates is work, also when no update shows the
    // working state.
    @Test func aBusySampleBetweenTwoPromptsIsWork() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1000))])
        monitor.now = .seconds(10)
        monitor.update([alertRow(a, .red(.prompt, since: 2000), busyAt: 1500)])
        expectEqual(monitor.notes.count, 2)
        expectEqual(monitor.sounds.count, 2)
    }

    @Test func yellowThenRedGivesOneNotificationAndOneSoundAtTheRedBox() {
        var monitor = Monitor()
        monitor.update([alertRow(a, .none)])
        monitor.update([alertRow(a, .yellow(since: 1000))])
        #expect(monitor.sounds.isEmpty)
        monitor.now = .seconds(10)
        monitor.update([alertRow(a, .red(.escalated, since: 601_000))])
        monitor.update([alertRow(a, .red(.escalated, since: 602_000))])
        expectEqual(monitor.notes.map(\.body), ["Finished"])
        expectEqual(monitor.sounds, [.seconds(10)])
    }

    @Test func eachSessionHasItsOwnRequirement() {
        var monitor = Monitor()
        let b = "bbbbbbbb-0000-4000-8000-000000000002"
        monitor.update([alertRow(a, .none), alertRow(b, .none)])
        monitor.update([alertRow(a, .red(.prompt, since: 1)), alertRow(b, .none)])
        monitor.now = .seconds(5)
        monitor.update([alertRow(a, .red(.prompt, since: 2)), alertRow(b, .red(.prompt, since: 3))])
        monitor.update([alertRow(a, .red(.prompt, since: 4)), alertRow(b, .red(.prompt, since: 5))])
        expectEqual(monitor.notes.map(\.sessionId), [a, b])
        expectEqual(monitor.sounds, [.zero, .seconds(5)])
    }

    @Test func moreThan3NewBoxesGiveOneSummaryNotification() {
        var monitor = Monitor()
        let ids = alertIds(8)
        monitor.update(ids.map { alertRow($0, .none) })
        monitor.update(ids.map { alertRow($0, .red(.escalated, since: 601_000)) })
        expectEqual(monitor.notes, [note("Bifrost", "8 sessions require attention", nil)])
        expectEqual(monitor.sounds.count, 1)
    }

    @Test func threeNewBoxesGiveThreeNotifications() {
        var monitor = Monitor()
        let ids = alertIds(3)
        monitor.update(ids.map { alertRow($0, .none) })
        monitor.update(ids.map { alertRow($0, .yellow(since: 1000)) })
        expectEqual(monitor.notes.map(\.sessionId), ids)
    }

    @Test func theSoundPlaysAtMostOnceEach2Seconds() {
        var monitor = Monitor()
        let ids = alertIds(3)
        monitor.update(ids.map { alertRow($0, .none) })
        for (index, time) in [Duration.zero, .milliseconds(1500), .seconds(2)].enumerated() {
            monitor.now = time
            monitor.update(
                ids.enumerated().map { place, id in
                    alertRow(id, place <= index ? .red(.prompt, since: 1) : .none)
                })
        }
        expectEqual(monitor.sounds, [.zero, .seconds(2)])
    }

    // takeEffects gives each effect one time.
    @Test func theEffectsOfAnUpdateComeOneTime() {
        var core = AlertMonitorCore()
        core.update(
            [alertRow(a, .none)], now: .zero, notifications: true, redBoxSound: true,
            focused: false)
        core.update(
            [alertRow(a, .red(.prompt, since: 1))], now: .zero, notifications: true,
            redBoxSound: true, focused: false)
        expectEqual(core.takeEffects().count, 2)
        #expect(core.takeEffects().isEmpty)
    }
}
