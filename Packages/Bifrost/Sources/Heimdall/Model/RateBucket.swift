// A rate a module can keep up, for its screen changes, log lines and calls: a bucket that holds
// burst ops and gets one back every refill. A batch takes its op count out, and at least one, so
// a flood of empty batches costs something too. The time is a Duration from any fixed start, so a
// test can step it by hand.
//
// Rather than a level that refills, the bucket keeps the time it'll be full again, and each op
// pushes that time on by one refill. An op fits while that time stays within burst refills of
// now. It's all whole Durations, so a refill that's due always counts, however the time was
// stepped to get there.
package struct RateBucket: Sendable {
    private let refill: Duration
    private let depth: Duration
    // When the bucket is full again, or nil while it's never been used.
    private var full: Duration?
    // The latest time seen. An earlier time counts as this one.
    private var last: Duration?

    // A rate of 0 would never refill, which no cap wants, and the refill time divides by it, so
    // it's a mistake in the caller rather than a bucket that's always empty.
    package init(burst: Int, perSecond: Int) {
        precondition(perSecond > 0, "A rate bucket needs a rate of at least one a second.")
        self.init(burst: burst, refillEvery: .seconds(1) / perSecond)
    }

    package init(burst: Int, refillEvery refill: Duration) {
        self.refill = refill
        depth = refill * burst
    }

    // True when the bucket had room for the cost, which it then takes. A refused batch takes
    // nothing, and a time earlier than the last one adds nothing.
    package mutating func take(_ cost: Int, at time: Duration) -> Bool {
        let now = max(last ?? time, time)
        last = now
        let after = max(full ?? now, now) + refill * max(cost, 1)
        guard after - now <= depth else { return false }
        full = after
        return true
    }
}
