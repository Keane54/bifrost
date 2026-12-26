import BifrostSessions
import Testing

@MainActor
@Suite("alert sound")
struct AlertSoundTests {
    // A test home never plays the alert sound aloud. The test gives a counter in place of the
    // real sound.
    @Test func aTestHomePlaysNoSound() async {
        await confirmation("a sound", expectedCount: 0) { played in
            appAlertSound(testHome: true) { played() }()
        }
        await confirmation("a sound", expectedCount: 1) { played in
            appAlertSound(testHome: false) { played() }()
        }
    }
}
