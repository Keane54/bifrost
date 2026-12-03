import Testing

@testable import Heimdall

// The change rate a module can keep up, with the standard caps: 20,000 ops at once, refilled at
// 5,000 a second.
private func standardBucket() -> RateBucket {
    RateBucket(
        burst: ModuleLimits.standard.rateBurst, perSecond: ModuleLimits.standard.ratePerSecond)
}

@Suite("Rate bucket")
struct RateBucketTests {
    @Test func aBurstPassesThenTheBucketEmpties() {
        var bucket = standardBucket()
        let burst = bucket.take(20_000, at: .zero)
        let next = bucket.take(1, at: .zero)
        #expect(burst)
        #expect(!next)
    }

    @Test func itRefillsAtTheRate() {
        var bucket = standardBucket()
        let burst = bucket.take(20_000, at: .zero)
        let tooMuch = bucket.take(5_001, at: .seconds(1))
        let refilled = bucket.take(5_000, at: .seconds(1))
        let more = bucket.take(1, at: .seconds(1))
        #expect(burst)
        #expect(!tooMuch)
        #expect(refilled)
        #expect(!more)
    }

    // However long the module waits, the bucket never holds more than the burst.
    @Test func itNeverHoldsMoreThanTheBurst() {
        var bucket = standardBucket()
        let first = bucket.take(1, at: .zero)
        let overBurst = bucket.take(20_001, at: .seconds(60))
        let fullBurst = bucket.take(20_000, at: .seconds(60))
        #expect(first)
        #expect(!overBurst)
        #expect(fullBurst)
    }

    // A time earlier than the last one adds nothing, and the refill after it still counts from
    // the latest time seen, so no stretch of time refills twice.
    @Test func timeGoingBackwardsDoesntRefillTwice() {
        var bucket = standardBucket()
        let burst = bucket.take(20_000, at: .seconds(1))
        let back = bucket.take(1, at: .zero)
        let refilled = bucket.take(5_000, at: .seconds(2))
        let more = bucket.take(1, at: .seconds(2))
        #expect(burst)
        #expect(!back)
        #expect(refilled)
        #expect(!more)
    }

    // An empty batch still costs one, so a flood of them runs the bucket dry.
    @Test func aBatchCostsAtLeastOne() {
        var bucket = RateBucket(burst: 2, perSecond: 1)
        let first = bucket.take(0, at: .zero)
        let second = bucket.take(0, at: .zero)
        let third = bucket.take(0, at: .zero)
        #expect(first)
        #expect(second)
        #expect(!third)
    }

    // The notification cap: ten at once, then one back every 6 s. The time steps a second at a
    // time, as a module that retries each second would, and the token is still back at exactly
    // 6 s rather than a hair later.
    @Test func aRefillEveryGivesOneTokenPerPeriod() {
        var bucket = RateBucket(burst: 10, refillEvery: .seconds(6))
        let burst = (0..<10).map { _ in bucket.take(1, at: .zero) }
        #expect(burst.allSatisfy { $0 })
        let early = (0..<6).map { bucket.take(1, at: .seconds($0)) }
        #expect(early.allSatisfy { !$0 })
        let back = bucket.take(1, at: .seconds(6))
        let again = bucket.take(1, at: .seconds(6))
        let late = bucket.take(1, at: .seconds(11) + .milliseconds(999))
        let next = bucket.take(1, at: .seconds(12))
        #expect(back)
        #expect(!again)
        #expect(!late)
        #expect(next)
    }
}
