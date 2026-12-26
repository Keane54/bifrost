import BifrostTestSupport
import Darwin
import Testing

@testable import BifrostFoundation

// Mach time units to a Duration, checked against the Mac's own time base, which is 1/1 on Intel
// and 125/3 on Apple silicon.
@Suite("Mach time")
struct MachTimeTests {
    @Test func ticksBecomeNanosecondsByTheTimeBase() throws {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        try #require(base.denom > 0)
        expectEqual(MachTime.duration(ticks: 0), .zero)
        let ticks: UInt64 = 3_000_000_000
        let nanoseconds = Int64(ticks * UInt64(base.numer) / UInt64(base.denom))
        let duration = MachTime.duration(ticks: ticks)
        // The sum goes through a Double, so it can be a nanosecond out.
        #expect(duration >= .nanoseconds(nanoseconds - 1))
        #expect(duration <= .nanoseconds(nanoseconds + 1))
    }

    // A count too large for Int64's nanoseconds stops at the largest rather than trapping.
    @Test func aHugeCountDoesntTrap() {
        #expect(MachTime.duration(ticks: .max) >= .seconds(9_000_000_000))
    }
}
