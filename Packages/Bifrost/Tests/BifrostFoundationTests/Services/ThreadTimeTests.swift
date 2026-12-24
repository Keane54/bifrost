import BifrostTestSupport
import Darwin
import Testing

// The time of a thread's own work (ThreadTime.swift).

@Suite("Thread time", .testTimeLimit)
struct ThreadTimeTests {
    // If it counted too little, every test that holds it against a limit would pass.
    @Test func workCounts() {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let time = threadTime {
            while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 20_000_000 {}
        }
        #expect(time > .milliseconds(15))
    }

    @Test func aWaitDoesNot() {
        #expect(threadTime { usleep(200_000) } < .milliseconds(100))
    }
}
