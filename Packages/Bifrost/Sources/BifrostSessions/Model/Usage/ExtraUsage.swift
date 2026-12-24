import Foundation

// Extra usage, which is what the account spends once it goes beyond its plan
// (docs/behaviour/usage.md, "Extra usage"). Nothing Bifrost receives says that credits are being
// used right now. What it can see is that the spend the account reports went up between two reads,
// so that's all it ever claims, and it says "on your account", as another device may be behind it.

// What the account answer reports about the credits, as the provider gives it. The amounts are in
// the provider's own unit and currency, and only ExtraUsageRules.money turns one into a text. A
// value that the answer leaves out is nil.
package struct ExtraUsageCredits: Sendable, Equatable {
    // The spend of this billing period.
    package var used: Double?
    // The spending limit of a billing period. nil doesn't mean that there's no limit.
    package var limit: Double?
    package var currency: String?

    package init(used: Double? = nil, limit: Double? = nil, currency: String? = nil) {
        self.used = used
        self.limit = limit
        self.currency = currency
    }
}

// The spend went up by the amount between these two reads, in milliseconds since 1970. While it
// keeps going up, from stays at the read before the first rise, and the amount is what was spent
// since then.
package struct CreditsRise: Sendable, Equatable {
    package var from: Int
    package var to: Int
    package var amount: Double

    package init(from: Int, to: Int, amount: Double) {
        self.from = from
        self.to = to
        self.amount = amount
    }
}

// Whether extra usage was on in the last good answer, and when that answer came. It outlives the
// other account values, as it's still worth showing with its time once they're too old.
package struct ExtraUsageStatus: Sendable, Equatable {
    package var on: Bool
    package var at: Int

    package init(on: Bool, at: Int) {
        self.on = on
        self.at = at
    }
}

package enum ExtraUsageRules {
    // Whether the Usage HUD and the notification show amounts. The unit comes from how Claude Code
    // describes the same fields. If the amounts are out by a hundred beside the provider's usage
    // page, `money` is what's wrong.
    package static let showsAmounts = true
    // How long a rise counts as recent after the read that showed it.
    package static let recent = UsageSource.accountMaxAge
    // A stretch of use is over once the spend hasn't gone up for this long. During steady use, two
    // rate limits in a row can put 40 minutes between two rises, and an agent can wait a while for
    // a build. The rest is room for spend that the provider reports late.
    package static let pause = Duration.seconds(3600)

    // The new values with the rise since the old ones. With no new rise, a recent one stays. When
    // the two reads can't be compared, the new one is only a starting point and has no rise.
    package static func next(_ new: AccountUsage, after old: AccountUsage?) -> AccountUsage {
        var next = new
        next.rise = nil
        guard let old, let before = old.credits?.used, let after = new.credits?.used,
            after >= before, comparable(old, new)
        else { return next }
        let last = old.rise.flatMap { isRecent($0, now: new.fetchedAt) ? $0 : nil }
        if after > before {
            next.rise = CreditsRise(
                from: last?.from ?? old.fetchedAt, to: new.fetchedAt,
                amount: (last?.amount ?? 0) + after - before)
        } else {
            next.rise = last
        }
        return next
    }

    package static func isRecent(_ rise: CreditsRise, now: Int) -> Bool {
        .milliseconds(now) - .milliseconds(rise.to) <= recent
    }

    // The end of the quiet time after a rise. Each rise moves it on, so a stretch of use gives one
    // notification however long it lasts.
    package static func quietUntil(after rise: CreditsRise) -> Int {
        rise.to + Int(pause / .milliseconds(1))
    }

    // True when a rise starts a new stretch of use, so it's worth a notification: it came after the
    // quiet time of the rise before it. A quiet time further ahead than a rise can set comes from
    // a clock that went back, so it doesn't count.
    package static func isNewStretch(_ rise: CreditsRise, quietUntil kept: Int?) -> Bool {
        guard let kept else { return true }
        return rise.to > kept || kept > quietUntil(after: rise)
    }

    // The title and the body of the notification. The amount is what was spent since the time in
    // the text, and never the total of the billing period.
    package static func text(
        _ rise: CreditsRise, currency: String?, now: Int, amounts: Bool = showsAmounts,
        zone: TimeZone = .current, locale: Locale = .autoupdatingCurrent
    ) -> (title: String, body: String) {
        let since = TimeText.clockOrDay(rise.from, now: now, zone: zone)
        let amount = amounts ? money(rise.amount, currency, locale: locale) : nil
        return (
            title: "Claude has used extra credits",
            body: amount.map { "Your account has used \($0) in extra credits since \(since)." }
                ?? "Your account has used extra credits since \(since).")
    }

    // The currencies without two decimals where macOS and ISO 4217 give the same number.
    private static let checkedCurrencies: Set = ["JPY"]

    // An amount of the answer as money, or nil for one that Bifrost can't show. This is the only
    // place that knows the unit. Claude Code documents minor units of the currency (cents for USD)
    // for the same fields in its own report, but the endpoint has no documentation. The currency
    // can be missing and no default is documented, so an amount without one has no text. Neither
    // has one in a currency with other decimals than two, unless it's in checkedCurrencies: macOS
    // and ISO 4217 don't agree on some, such as HUF, and the amount would be out by a hundred.
    static func money(_ reported: Double, _ currency: String?, locale: Locale) -> String? {
        guard let code = currency?.uppercased(), Locale.commonISOCurrencyCodes.contains(code),
            (0..<1e12).contains(reported), reported == 0 || reported >= 1
        else { return nil }
        let digits = NumberFormatter()
        digits.numberStyle = .currency
        digits.currencyCode = code
        guard digits.maximumFractionDigits == 2 || checkedCurrencies.contains(code) else {
            return nil
        }
        let amount = Decimal(reported) / pow(Decimal(10), digits.maximumFractionDigits)
        return MoneyText.text(amount, currency: code, locale: locale)
    }

    // Two reads can be compared when they're in one currency and in the same windows. The time
    // between them doesn't matter, as the texts say since when. After hours of failed polls that's
    // the only sign that something was spent in the meantime. Another account almost always resets
    // at other times, so the windows tell a change of account apart without a look at who's signed
    // in. A 5-hour window that was over by the new read can differ, or the first use of a new day
    // wouldn't count.
    private static func comparable(_ old: AccountUsage, _ new: AccountUsage) -> Bool {
        guard new.fetchedAt > old.fetchedAt, old.credits?.currency == new.credits?.currency else {
            return false
        }
        let week = sameReset(old.limits.sevenDay, new.limits.sevenDay)
        let fiveHours = sameReset(old.limits.fiveHour, new.limits.fiveHour)
        // A plan can have no 7-day window, and then the 5-hour one has to match.
        if old.limits.sevenDay == nil, new.limits.sevenDay == nil { return fiveHours == true }
        let isOver = old.limits.fiveHour.map { $0.resetsAt <= new.fetchedAt } ?? false
        return week == true && (fiveHours != false || isOver)
    }

    // Whether the two windows reset together, or nil when one of them is missing.
    private static func sameReset(_ a: RateWindow?, _ b: RateWindow?) -> Bool? {
        guard let a, let b else { return nil }
        let step = Duration.milliseconds(a.resetsAt) - .milliseconds(b.resetsAt)
        return max(step, Duration.zero - step) <= UsageAlertRules.samePeriod
    }
}

// The extra usage of the Usage HUD: the notice, and the block at the bottom with a value and a
// detail under it.
package struct ExtraUsageView: Sendable, Equatable {
    // The amber notice, while a rise is recent.
    package var notice: String?
    // What was spent, or whether extra usage is on when there's no amount to show. There's always
    // a value, also when Bifrost doesn't know.
    package var value: String
    package var detail: String

    package static let noticeDetail = "On your account, from any device."
    package static let label = "Extra usage"
    package static let on = "On"
    package static let off = "Off"
    package static let notKnown = "-"
    package static let spent = "Spent this billing period"
    package static let nothingSpent = "Nothing spent this billing period"
    // Without this, extra usage that's on with no notice reads as if nothing was spent.
    package static let spendUnknown = "Spend unknown"
    // The answer says off both when it's turned off and when the credits can't pay for more.
    package static let disabled = "Disabled or used up"
    package static let unavailable = "Unavailable"
    package static let manage = "Manage usage"
    package static let managePage: URL = {
        guard let url = URL(string: "https://claude.ai/settings/usage") else {
            preconditionFailure("bad usage page URL")
        }
        return url
    }()

    package init(
        notice: String? = nil, value: String = notKnown, detail: String = unavailable
    ) {
        self.notice = notice
        self.value = value
        self.detail = detail
    }

    // The link to the provider's page shows once Bifrost knows about the extra usage of an account.
    package var hasLink: Bool { value != Self.notKnown }

    // The texts for the last known status and the account values. Values that are too old say
    // nothing about the spend, so then only the status is left, with its time, as after an expired
    // login it can be another account's. Only an answer that gives a spend of zero reads as nothing
    // spent. A spend that `money` has no text for is unknown to the reader too.
    package static func of(
        _ account: AccountUsage?, status: ExtraUsageStatus?, now: Int,
        amounts: Bool = ExtraUsageRules.showsAmounts, zone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> ExtraUsageView {
        var view = ExtraUsageView()
        if let status { view.value = status.on ? on : off }
        guard case .account(let account) = UsageSource.pick(nil, now: now, account) else {
            if let status {
                let at = TimeText.clockOrDay(status.at, now: now, zone: zone)
                view.detail =
                    status.on ? "As of \(at), newer spend unknown" : "\(disabled), as of \(at)"
            }
            return view
        }
        let spend = amounts ? account.credits.flatMap { spend($0, locale: locale) } : nil
        if let spend { view.value = spend.amount }
        switch status?.on {
        case true?:
            let none = account.credits?.used == 0
            view.detail = spend.map { $0.left ?? spent } ?? (none ? nothingSpent : spendUnknown)
        case false?: view.detail = disabled
        // What's left of the limit only means something while extra usage is on.
        case nil where spend != nil: view.detail = spent
        case nil: break
        }
        if let rise = account.rise, ExtraUsageRules.isRecent(rise, now: now) {
            let since = TimeText.clockOrDay(rise.from, now: now, zone: zone)
            view.notice = "Extra credits used since \(since)"
        }
        return view
    }

    // The amount spent, and what's left when the answer gives a limit. A missing limit doesn't mean
    // that there's none, so nothing says "unlimited". nil with nothing spent or no text for it.
    private static func spend(
        _ credits: ExtraUsageCredits, locale: Locale
    ) -> (amount: String, left: String?)? {
        func money(_ amount: Double) -> String? {
            ExtraUsageRules.money(amount, credits.currency, locale: locale)
        }
        guard let used = credits.used, used > 0, let usedText = money(used) else { return nil }
        guard let limit = credits.limit, let limitText = money(limit),
            let left = money(max(0, limit - used))
        else { return (usedText, nil) }
        return ("\(usedText) of \(limitText)", "\(left) left this billing period")
    }
}
