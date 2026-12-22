import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// The rules and the lines of extra usage (docs/behaviour/usage.md, "Extra usage"). Every answer
// here is made up. The zone is UTC, so the times don't change with the zone of the computer.

private let start = utcMs(2026, 11, 10, 14, 5)
private let minute = 60_000
private let hour = 60 * minute
private let day = 24 * hour
private let weekReset = utcMs(2026, 11, 13, 13, 0)

private func week(_ percent: Double = 40, resetsAt: Int = weekReset) -> RateLimits {
    RateLimits(sevenDay: RateWindow(usedPercent: percent, resetsAt: resetsAt))
}

private func five(_ percent: Double = 40, resetsAt: Int = start + hour) -> RateLimits {
    RateLimits(fiveHour: RateWindow(usedPercent: percent, resetsAt: resetsAt))
}

private func read(
    _ used: Double?, after minutes: Int = 0, _ limits: RateLimits = week(),
    currency: String? = "USD", limit: Double? = nil, on: Bool? = true, rise: CreditsRise? = nil
) -> AccountUsage {
    AccountUsage(
        fetchedAt: start + minutes * minute, limits: limits, extraUsage: on,
        credits: ExtraUsageCredits(used: used, limit: limit, currency: currency), rise: rise)
}

private let firstRise = CreditsRise(from: start, to: start + 5 * minute)

private func rise(_ new: AccountUsage, after old: AccountUsage?) -> CreditsRise? {
    ExtraUsageRules.next(new, after: old).rise
}

@Suite("extra usage")
struct ExtraUsageTests {
    @Test func aHigherSpendIsARiseBetweenTheTwoReads() {
        #expect(rise(read(101, after: 5), after: read(100)) == firstRise)
        // The first spend of a period counts, and so does one just before the credits ran out.
        #expect(rise(read(1, after: 5), after: read(0)) == firstRise)
        #expect(rise(read(101, after: 5, on: false), after: read(100)) == firstRise)
        // The other values are the new ones.
        #expect(
            ExtraUsageRules.next(read(101, after: 5), after: read(100))
                == read(101, after: 5, rise: firstRise))
    }

    // A spend above nothing says only that credits were used at some time in the period.
    @Test func oneReadAndTheSameSpendAreNoRise() {
        #expect(rise(read(4000), after: nil) == nil)
        #expect(rise(read(4000, after: 5), after: read(4000)) == nil)
        #expect(rise(read(nil, after: 5), after: read(100)) == nil)
        #expect(rise(read(100, after: 5), after: read(nil)) == nil)
    }

    @Test func aRiseStaysFor15MinutesWhileTheSpendStaysTheSame() {
        let old = read(101, after: 5, rise: firstRise)
        #expect(rise(read(101, after: 10), after: old) == firstRise)
        #expect(rise(read(101, after: 20), after: old) == firstRise)
        #expect(rise(read(101, after: 21), after: old) == nil)
    }

    // While the spend keeps going up, the time in the texts stays at the start of it. Once the last
    // rise is old, the next one starts a new time.
    @Test func aStretchOfRisesKeepsItsFirstTime() {
        var last = read(100)
        for step in 1...12 {
            last = ExtraUsageRules.next(read(100 + Double(step), after: step * 5), after: last)
            #expect(last.rise == CreditsRise(from: start, to: start + step * 5 * minute))
        }
        // One poll with the same spend doesn't end it.
        last = ExtraUsageRules.next(read(112, after: 65), after: last)
        last = ExtraUsageRules.next(read(113, after: 70), after: last)
        #expect(last.rise == CreditsRise(from: start, to: start + 70 * minute))
        for minutes in [75, 80, 85, 90] {
            last = ExtraUsageRules.next(read(113, after: minutes), after: last)
        }
        #expect(last.rise == nil)
        #expect(
            rise(read(114, after: 95), after: last)
                == CreditsRise(from: start + 90 * minute, to: start + 95 * minute))
    }

    // Two accounts can have the same week, so a 5-hour window in both answers has to match as well.
    // A new one that starts with the use, or one that's gone, leaves it to the week.
    @Test func theFiveHourWindowHasToMatchWhenBothAnswersHaveOne() {
        func both(_ fiveReset: Int) -> RateLimits {
            RateLimits(fiveHour: five(resetsAt: fiveReset).fiveHour, sevenDay: week().sevenDay)
        }
        let old = read(100, both(start + hour))
        #expect(rise(read(101, after: 5, both(start + hour)), after: old) == firstRise)
        #expect(rise(read(101, after: 5, both(start + 3 * hour)), after: old) == nil)
        #expect(rise(read(101, after: 5), after: old) == firstRise)
        #expect(rise(read(101, after: 5, both(start + hour)), after: read(100)) == firstRise)
    }

    // Each of these only sets a new starting point: a new billing period, another account (its week
    // resets at another time), another currency and reads too far apart to say when.
    @Test func readsThatCannotBeComparedAreNoRise() {
        let old = read(100, after: 0, rise: CreditsRise(from: start - 5 * minute, to: start))
        #expect(rise(read(3, after: 5), after: old) == nil)
        #expect(rise(read(900, after: 5, week(resetsAt: weekReset + 7 * hour)), after: old) == nil)
        #expect(rise(read(900, after: 5, five()), after: old) == nil)
        #expect(rise(read(900, after: 5, currency: "EUR"), after: old) == nil)
        #expect(rise(read(900, after: 31), after: old) == nil)
        #expect(rise(read(900, after: 30), after: old) != nil)
        // The clock of the Mac went back.
        #expect(rise(read(900, after: -5), after: old) == nil)
        // The provider's reset time moves a little in the same week.
        #expect(rise(read(900, after: 5, week(resetsAt: weekReset - minute)), after: old) != nil)
    }

    // A plan with no 7-day window goes by its 5-hour one.
    @Test func aPlanWithOnlyAFiveHourWindowGoesByThatOne() {
        #expect(rise(read(101, after: 5, five()), after: read(100, five())) == firstRise)
        let next = five(resetsAt: start + 6 * hour)
        #expect(rise(read(101, after: 5, next), after: read(100, five())) == nil)
    }

    @Test func aRiseKeepsQuietForFiveHoursOrUntilAFullWeekResets() {
        func quiet(_ limits: RateLimits, kept: Int? = nil) -> Int {
            ExtraUsageRules.quietUntil(after: firstRise, limits, kept: kept)
        }
        let fiveHours = firstRise.to + 5 * hour
        #expect(quiet(week()) == fiveHours)
        #expect(quiet(five(100)) == fiveHours)
        #expect(quiet(week(100)) == weekReset)
        #expect(quiet(week(99.4)) == fiveHours)
        // It never moves back, and a reset too far away to be true doesn't count.
        #expect(quiet(week(), kept: weekReset) == weekReset)
        #expect(quiet(week(), kept: start) == fiveHours)
        #expect(quiet(week(100, resetsAt: start + 30 * day)) == fiveHours)
    }

    // The provider can report spend from before the reset a little late, so the first read of a new
    // stretch comes more than 15 minutes after the quiet time.
    @Test func aNewStretchStartsAfterTheQuietTime() {
        #expect(ExtraUsageRules.isNewStretch(firstRise, quietUntil: nil))
        #expect(!ExtraUsageRules.isNewStretch(firstRise, quietUntil: start + hour))
        #expect(!ExtraUsageRules.isNewStretch(firstRise, quietUntil: start - 15 * minute))
        #expect(ExtraUsageRules.isNewStretch(firstRise, quietUntil: start - 16 * minute))
    }

    @Test func theLinesSayOnlyWhatIsKnown() {
        func view(_ account: AccountUsage?, after minutes: Int = 5) -> ExtraUsageView? {
            ExtraUsageView.of(account, now: start + minutes * minute, zone: .gmt)
        }
        #expect(view(nil) == nil)
        #expect(view(AccountUsage(fetchedAt: start, limits: week(100))) == nil)
        #expect(view(read(0)) == ExtraUsageView(status: "Extra usage is on."))
        #expect(
            view(read(nil, on: false)) == ExtraUsageView(status: "Extra usage is off or used up."))
        // The spend of earlier in the period is no notice.
        #expect(
            view(read(1234))
                == ExtraUsageView(
                    status: "Extra usage is on.", spent: "Spent this billing period: US$12.34"))
        #expect(
            view(read(101, after: 5, rise: firstRise))
                == ExtraUsageView(
                    notice: "Extra usage credits used since 14:05", status: "Extra usage is on.",
                    spent: "Spent this billing period: US$1.01"))
        // Values more than 15 minutes old say nothing.
        #expect(view(read(1234), after: 16) == nil)
    }

    // The amounts are in minor units of the currency, and yen have none. With no currency, or one
    // that doesn't exist, there's no amount.
    @Test func theAmountsUseTheCurrencyOfTheAnswer() {
        func spent(_ used: Double, _ currency: String?, limit: Double? = nil) -> String? {
            ExtraUsageView.of(read(used, currency: currency, limit: limit), now: start)?.spent
        }
        #expect(spent(1234, "gbp") == "Spent this billing period: £12.34")
        #expect(spent(1234, "JPY")?.hasSuffix("1,234") == true)
        #expect(spent(1234, nil) == nil)
        #expect(spent(1234, "ZZZ") == nil)
        #expect(
            spent(1234, "USD", limit: 5000)
                == "Spent this billing period: US$12.34 of US$50.00, US$37.66 left")
        // A spend over the limit leaves nothing.
        #expect(
            spent(5100, "USD", limit: 5000)
                == "Spent this billing period: US$51.00 of US$50.00, US$0.00 left")
    }
}
