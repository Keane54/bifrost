import BifrostTestSupport
import Testing

@testable import BifrostSessions

@Suite("poll interval")
struct PollIntervalTests {
    @Test("the normal interval applies to a visible window")
    func visible() {
        expectEqual(RegistryTiming.pollInterval(.seconds(2), visible: true), .seconds(2))
    }

    @Test("a hidden window uses 15 seconds")
    func hidden() {
        expectEqual(RegistryTiming.hiddenPoll, .seconds(15))
        expectEqual(RegistryTiming.pollInterval(.seconds(2), visible: false), .seconds(15))
    }

    @Test("a normal interval above 15 seconds stays while hidden")
    func longStays() {
        expectEqual(RegistryTiming.pollInterval(.seconds(30), visible: false), .seconds(30))
    }
}
