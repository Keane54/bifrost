import Darwin

// The time the work costs this thread, for a test that says it isn't slow. By the clock it would
// also count what else the Mac is doing, and a busy Mac would fail the test. What the work does on
// another thread isn't counted and neither is a wait, so it's only for work that does neither.
package func threadTime(_ work: () -> Void) -> Duration {
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    work()
    return .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
}
