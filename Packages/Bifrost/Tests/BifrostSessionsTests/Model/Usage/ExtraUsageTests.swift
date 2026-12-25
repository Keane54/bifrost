import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// The rules and the texts of extra usage (docs/behaviour/usage.md, "Extra usage"). Every answer
// here is made up. The zone is UTC, so the times don't change with the zone of the computer.

private let start = utcMs(2026, 11, 10, 14, 5)
private let minute = 60_000
private let hour = 60 * minute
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

private let us = Locale(identifier: "en_US")
private let firstRise = CreditsRise(from: start, to: start + 5 * minute, amount: 1)

private func rise(_ new: AccountUsage, after old: AccountUsage?) -> CreditsRise? {
    ExtraUsageRules.next(new, after: old).rise
}

// A state of the block of extra usage: whether it's on in the last answer, the account values, the
// minutes since then, and the two texts. Missing information never reads as off, no news about the
// spend never reads as nothing spent, and a spend that can't be written as money counts as unknown.
private struct BlockState: CustomTestStringConvertible {
    var testDescription: String
    var on: Bool?
    var account: AccountUsage?
    var minutes = 5
    var amounts = true
    var value: String
    var detail: String

    init(
        _ name: String, on: Bool?, _ account: AccountUsage?, after minutes: Int = 5,
        amounts: Bool = true, _ value: String, _ detail: String
    ) {
        testDescription = name
        self.on = on
        self.account = account
        self.minutes = minutes
        self.amounts = amounts
        self.value = value
        self.detail = detail
    }
}

private let limited = read(1234, limit: 5000)
private let blockStates = [
    BlockState(
        "spent, with a limit", on: true, limited,
        "$12.34 of $50.00", "$37.66 left this billing period"),
    BlockState("spent, no limit", on: true, read(1234), "$12.34", "Spent this billing period"),
    BlockState(
        "spent and off", on: false, limited, "$12.34 of $50.00", "Disabled or used up"),
    BlockState(
        "spent and off, no limit", on: false, read(1234), "$12.34", "Disabled or used up"),
    BlockState("nothing spent", on: true, read(0), "On", "Nothing spent this billing period"),
    BlockState(
        "nothing spent, 15 minutes old", on: true, read(0), after: 15,
        "On", "Nothing spent this billing period"),
    BlockState("on, no spend in the answer", on: true, read(nil), "On", "Spend unknown"),
    BlockState(
        "on, no currency", on: true, read(1234, currency: nil), "On", "Spend unknown"),
    BlockState("on, amounts out", on: true, limited, amounts: false, "On", "Spend unknown"),
    BlockState("off", on: false, read(0), "Off", "Disabled or used up"),
    BlockState("off, no spend in the answer", on: false, read(nil), "Off", "Disabled or used up"),
    BlockState(
        "on and old", on: true, limited, after: 16, "On", "As of 14:05, newer spend unknown"),
    BlockState(
        "on, values cleared", on: true, nil, after: 1, "On", "As of 14:05, newer spend unknown"),
    BlockState(
        "off and old", on: false, limited, after: 16, "Off", "Disabled or used up, as of 14:05"),
    BlockState(
        "off since yesterday", on: false, nil, after: 24 * 60,
        "Off", "Disabled or used up, as of Tue 14:05"),
    BlockState("not known", on: nil, nil, "-", "Unavailable"),
    BlockState("not known, values without a status", on: nil, read(0), "-", "Unavailable"),
    // Nothing says that what's left can be used.
    BlockState(
        "spent, no status", on: nil, limited, "$12.34 of $50.00", "Spent this billing period"),
]

@Suite("extra usage")
struct ExtraUsageTests {
    @Test func aHigherSpendIsARiseBetweenTheTwoReads() {
        #expect(rise(read(101, after: 5), after: read(100)) == firstRise)
        // The first spend of a period counts, and so does one just before the credits ran out.
        #expect(rise(read(1, after: 5), after: read(0)) == firstRise)
        #expect(rise(read(142, after: 5), after: read(100))?.amount == 42)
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

    // While the spend keeps going up, the time in the texts stays at the start of it and the amount
    // is what was spent since then. Once the last rise is old, the next one starts again.
    @Test func aStretchOfRisesKeepsItsFirstTime() {
        var last = read(100)
        for step in 1...12 {
            last = ExtraUsageRules.next(read(100 + Double(step), after: step * 5), after: last)
            #expect(
                last.rise
                    == CreditsRise(
                        from: start, to: start + step * 5 * minute, amount: Double(step)))
        }
        // One poll with the same spend doesn't end it.
        last = ExtraUsageRules.next(read(112, after: 65), after: last)
        last = ExtraUsageRules.next(read(113, after: 70), after: last)
        #expect(last.rise == CreditsRise(from: start, to: start + 70 * minute, amount: 13))
        for minutes in [75, 80, 85, 90] {
            last = ExtraUsageRules.next(read(113, after: minutes), after: last)
        }
        #expect(last.rise == nil)
        #expect(
            rise(read(114, after: 95), after: last)
                == CreditsRise(from: start + 90 * minute, to: start + 95 * minute, amount: 1))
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
        // The old window was over by the new read, so a new one is no sign of another account. The
        // week still has to match.
        let today = both(start + 5 * hour)
        #expect(rise(read(101, after: 5, today), after: read(100, both(start - hour))) == firstRise)
        let ending = read(100, both(start + 5 * minute))
        #expect(rise(read(101, after: 5, today), after: ending) == firstRise)
        #expect(rise(read(101, after: 4, today), after: ending) == nil)
        var other = today
        other.sevenDay = week(resetsAt: weekReset + 7 * hour).sevenDay
        #expect(rise(read(101, after: 5, other), after: ending) == nil)
    }

    // Each of these only sets a new starting point: a new billing period, another account (its week
    // resets at another time) and another currency.
    @Test func readsThatCannotBeComparedAreNoRise() {
        let before = CreditsRise(from: start - 5 * minute, to: start, amount: 1)
        let old = read(100, after: 0, rise: before)
        #expect(rise(read(3, after: 5), after: old) == nil)
        #expect(rise(read(900, after: 5, week(resetsAt: weekReset + 7 * hour)), after: old) == nil)
        #expect(rise(read(900, after: 5, five()), after: old) == nil)
        #expect(rise(read(900, after: 5, currency: "EUR"), after: old) == nil)
        // The clock of the Mac went back.
        #expect(rise(read(900, after: -5), after: old) == nil)
        // The provider's reset time moves a little in the same week.
        #expect(rise(read(900, after: 5, week(resetsAt: weekReset - minute)), after: old) != nil)
    }

    // Failed polls or a night's sleep can put hours between two reads. What was spent in between
    // still counts, from the time of the first one, and an old rise before it doesn't.
    @Test func hoursBetweenTheReadsDoNotHideTheSpend() {
        let before = CreditsRise(from: start - 5 * minute, to: start, amount: 1)
        let old = read(100, after: 0, rise: before)
        for minutes in [50, 14 * 60] {
            #expect(
                rise(read(900, after: minutes), after: old)
                    == CreditsRise(from: start, to: start + minutes * minute, amount: 800))
            #expect(rise(read(100, after: minutes), after: old) == nil)
        }
    }

    // A plan with no 7-day window goes by its 5-hour one.
    @Test func aPlanWithOnlyAFiveHourWindowGoesByThatOne() {
        #expect(rise(read(101, after: 5, five()), after: read(100, five())) == firstRise)
        let next = five(resetsAt: start + 6 * hour)
        #expect(rise(read(101, after: 5, next), after: read(100, five())) == nil)
    }

    // An hour with no rise ends a stretch. A quiet time that no rise can have set doesn't count, as
    // the clock of the Mac went back.
    @Test func aStretchEndsAfterAnHourWithNoRise() {
        let quiet = ExtraUsageRules.quietUntil(after: firstRise)
        #expect(quiet == firstRise.to + hour)
        func isNew(_ to: Int, _ kept: Int?) -> Bool {
            ExtraUsageRules.isNewStretch(
                CreditsRise(from: to - 5 * minute, to: to, amount: 1), quietUntil: kept)
        }
        #expect(isNew(firstRise.to, nil))
        #expect(!isNew(firstRise.to + 40 * minute, quiet))
        #expect(!isNew(quiet, quiet))
        #expect(isNew(quiet + minute, quiet))
        #expect(isNew(firstRise.to - 5 * hour, quiet))
    }

    // The amount is the rise and never the total. It stays out until the amounts are checked, and
    // with no currency, as no default is documented.
    @Test func theNotificationGivesTheRiseOrNoAmount() {
        func body(_ amount: Double, _ currency: String?, amounts: Bool = true) -> String {
            let rise = CreditsRise(from: start, to: start + 5 * minute, amount: amount)
            let text = ExtraUsageRules.text(
                rise, currency: currency, now: rise.to, amounts: amounts, zone: .gmt, locale: us)
            #expect(text.title == "Claude has used extra credits")
            return text.body
        }
        let noAmount = "Your account has used extra credits since 14:05."
        #expect(body(42, "USD") == "Your account has used $0.42 in extra credits since 14:05.")
        #expect(body(42, "EUR") == "Your account has used €0.42 in extra credits since 14:05.")
        #expect(body(42, "USD", amounts: false) == noAmount)
        #expect(body(42, nil) == noAmount)
        #expect(body(0.4, "USD") == noAmount)
        #expect(ExtraUsageRules.showsAmounts)
    }

    // Each state of the block at the bottom of the panel (BlockState). The link is there unless
    // nothing is known.
    @Test(arguments: blockStates)
    fileprivate func theBlockSaysOnlyWhatIsKnown(_ state: BlockState) {
        let view = ExtraUsageView.of(
            state.account, status: state.on.map { ExtraUsageStatus(on: $0, at: start) },
            now: start + state.minutes * minute, amounts: state.amounts, zone: .gmt, locale: us)
        #expect(view == ExtraUsageView(value: state.value, detail: state.detail))
        #expect(view.hasLink == (state.value != "-"))
    }

    @Test func theNoticeComesFromFreshValues() {
        func notice(
            _ account: AccountUsage?, after minutes: Int = 5, amounts: Bool = true
        ) -> String? {
            ExtraUsageView.of(
                account, status: nil, now: start + minutes * minute, amounts: amounts, zone: .gmt,
                locale: us
            ).notice
        }
        #expect(notice(nil) == nil)
        // A limit at 100% and the spend of earlier in the period are no notice.
        #expect(notice(AccountUsage(fetchedAt: start, limits: week(100))) == nil)
        #expect(notice(read(1234)) == nil)
        let used = read(1234, after: 5, rise: firstRise)
        #expect(notice(used) == "Extra credits used since 14:05")
        // It doesn't depend on the amounts.
        #expect(notice(used, amounts: false) == "Extra credits used since 14:05")
        // Values more than 15 minutes old say nothing.
        #expect(notice(used, after: 21) == nil)
    }

    // The amounts are in minor units of the currency of the answer, and yen have none. The region
    // of the person sets the format and never the currency. With no currency, or one that doesn't
    // exist, there's no amount.
    @Test func theAmountsKeepTheCurrencyOfTheAnswer() {
        func amount(
            _ used: Double, _ currency: String?, limit: Double? = nil, locale: Locale = us
        ) -> String? {
            let view = ExtraUsageView.of(
                read(used, currency: currency, limit: limit),
                status: ExtraUsageStatus(on: true, at: start), now: start, amounts: true,
                locale: locale)
            return view.value == "On" ? nil : "\(view.value), \(view.detail)"
        }
        let period = ", Spent this billing period"
        #expect(amount(123_456, "usd") == "$1,234.56" + period)
        #expect(amount(1234, "GBP") == "£12.34" + period)
        #expect(amount(1234, "JPY") == "¥1,234" + period)
        #expect(amount(1234, "USD", locale: Locale(identifier: "en_GB")) == "$12.34" + period)
        // Only US dollars have the plain sign where another dollar could be meant.
        #expect(amount(1234, "CAD", locale: Locale(identifier: "en_GB")) == "CA$12.34" + period)
        #expect(
            amount(1234, "EUR", locale: Locale(identifier: "de_DE")) == "12,34\u{A0}€" + period)
        #expect(amount(1234, nil) == nil)
        #expect(amount(1234, "ZZZ") == nil)
        // macOS gives the first five no decimals and ISO 4217 gives them two. The dinar has three.
        for code in ["HUF", "IDR", "COP", "PKR", "RSD", "KWD"] {
            #expect(amount(12_345, code) == nil, "\(code)")
        }
        #expect(
            amount(1234, "USD", limit: 5000)
                == "$12.34 of $50.00, $37.66 left this billing period")
        // A spend over the limit leaves nothing.
        #expect(
            amount(5100, "USD", limit: 5000) == "$51.00 of $50.00, $0.00 left this billing period")
    }
}
