// The change rate a module can keep up: a bucket that holds burst ops and refills at perSecond. A
// batch takes its op count out, and at least one, so a flood of empty batches costs something
// too. The time is a Duration from any fixed start, so a test can step it by hand.
package struct RateBucket: Sendable {
    private let burst: Double
    private let perSecond: Double
    private var level: Double
    private var last: Duration?

    package init(burst: Int, perSecond: Int) {
        self.burst = Double(burst)
        self.perSecond = Double(perSecond)
        level = Double(burst)
    }

    // True when the bucket had room for the cost, which it then takes. A refused batch takes
    // nothing, and a time earlier than the last one adds nothing.
    package mutating func take(_ cost: Int, at now: Duration) -> Bool {
        if let last, now > last {
            level = min(burst, level + (now - last) / .seconds(1) * perSecond)
        }
        last = max(last ?? now, now)
        let price = Double(max(cost, 1))
        guard level >= price else { return false }
        level -= price
        return true
    }
}
