import Foundation

// Extra usage, which is what the account spends once it goes beyond its plan
// (docs/behaviour/usage.md, "Extra usage"). Nothing Bifrost receives says that credits are being
// used right now. What it can see is that the spend the account reports went up between two reads,
// so that's all it ever claims, and it says "on your account", as another device may be behind it.

// What the account answer reports about the credits, as the provider gives it. The amounts are in
// the provider's own unit, and only ExtraUsageView.amount turns one into money. A value that the
// answer leaves out is nil.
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

// The spend went up between these two reads, in milliseconds since 1970. While it keeps going up,
// from stays at the read before the first rise.
package struct CreditsRise: Sendable, Equatable {
    package var from: Int
    package var to: Int

    package init(from: Int, to: Int) {
        self.from = from
        self.to = to
    }
}

package enum ExtraUsageRules {
    // Two reads further apart than this say too little about when the credits were used.
    package static let maxGap = Duration.seconds(1800)
    // How long a rise counts as recent after the read that showed it.
    package static let recent = UsageSource.accountMaxAge
    // How long each rise keeps the notification quiet, at the least.
    package static let quietAfterRise = Duration.seconds(18_000)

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
            next.rise = CreditsRise(from: last?.from ?? old.fetchedAt, to: new.fetchedAt)
        } else {
            next.rise = last
        }
        return next
    }

    package static func isRecent(_ rise: CreditsRise, now: Int) -> Bool {
        .milliseconds(now) - .milliseconds(rise.to) <= recent
    }

    // True when a rise starts a new stretch of use, so it's worth a notification. Its first read
    // has to come after the quiet time, with some room for spend that the provider reports late.
    package static func isNewStretch(_ rise: CreditsRise, quietUntil: Int?) -> Bool {
        guard let quietUntil else { return true }
        return .milliseconds(rise.from) > .milliseconds(quietUntil) + UsageAlertRules.samePeriod
    }

    // How long to stay quiet after a rise: five hours, or until the 7-day window resets when that's
    // full. A 5-hour window always resets within the five hours. Every rise moves it on, so a
    // stretch of use gives one notification however long it lasts. A full window only sets the
    // length here, it never counts as a sign of spending.
    package static func quietUntil(after rise: CreditsRise, _ limits: RateLimits, kept: Int?)
        -> Int
    {
        let furthest = Duration.milliseconds(rise.to) + UsageAlertRules.maxKeptAhead
        let least = rise.to + Int(quietAfterRise / .milliseconds(1))
        let quiet = max(least, kept ?? least)
        guard let week = limits.sevenDay, week.usedPercent.rounded() >= 100,
            .milliseconds(week.resetsAt) <= furthest
        else { return quiet }
        return max(quiet, week.resetsAt)
    }

    // The title and the body of the notification.
    package static func text(_ rise: CreditsRise, now: Int, zone: TimeZone = .current)
        -> (title: String, body: String)
    {
        let since = TimeText.clockOrDay(rise.from, now: now, zone: zone)
        return (
            title: "Extra usage credits were used",
            body: "Your account has used extra usage credits since \(since). Click to see your "
                + "usage.")
    }

    // Two reads can be compared when they're close together, in one currency and in the same
    // windows. Another account almost always resets at other times, so the windows tell a change of
    // account apart without a look at who's signed in. A rise across a reset waits for the next
    // read.
    private static func comparable(_ old: AccountUsage, _ new: AccountUsage) -> Bool {
        let gap = Duration.milliseconds(new.fetchedAt) - .milliseconds(old.fetchedAt)
        guard gap > .zero, gap <= maxGap, old.credits?.currency == new.credits?.currency else {
            return false
        }
        let week = sameReset(old.limits.sevenDay, new.limits.sevenDay)
        let fiveHours = sameReset(old.limits.fiveHour, new.limits.fiveHour)
        // A plan can have no 7-day window, and then the 5-hour one has to match.
        if old.limits.sevenDay == nil, new.limits.sevenDay == nil { return fiveHours == true }
        return week == true && fiveHours != false
    }

    // Whether the two windows reset together, or nil when one of them is missing.
    private static func sameReset(_ a: RateWindow?, _ b: RateWindow?) -> Bool? {
        guard let a, let b else { return nil }
        let step = Duration.milliseconds(a.resetsAt) - .milliseconds(b.resetsAt)
        return max(step, Duration.zero - step) <= UsageAlertRules.samePeriod
    }
}

// The extra usage lines of the Usage HUD. Each one is nil when there's nothing true to say.
package struct ExtraUsageView: Sendable, Equatable {
    // The amber notice, while a rise is recent.
    package var notice: String?
    // Whether extra usage is on.
    package var status: String?
    // The spend of the billing period.
    package var spent: String?

    package static let noticeDetail = "On your account, from any device."
    package static let on = "Extra usage is on."
    // The answer says off both when it's turned off and when no credits are left.
    package static let off = "Extra usage is off or used up."
    package static let manage = "Manage usage"
    package static let managePage: URL = {
        guard let url = URL(string: "https://claude.ai/settings/usage") else {
            preconditionFailure("bad usage page URL")
        }
        return url
    }()

    package init(notice: String? = nil, status: String? = nil, spent: String? = nil) {
        self.notice = notice
        self.status = status
        self.spent = spent
    }

    // The lines of the account values, or nil when the values are too old or say nothing about
    // extra usage.
    package static func of(_ account: AccountUsage?, now: Int, zone: TimeZone = .current)
        -> ExtraUsageView?
    {
        guard case .account(let account) = UsageSource.pick(nil, now: now, account),
            account.extraUsage != nil || account.credits != nil
        else { return nil }
        var view = ExtraUsageView(
            status: account.extraUsage.map { $0 ? on : off }, spent: account.credits.flatMap(spent))
        if let rise = account.rise, ExtraUsageRules.isRecent(rise, now: now) {
            let since = TimeText.clockOrDay(rise.from, now: now, zone: zone)
            view.notice = "Extra usage credits used since \(since)"
        }
        return view
    }

    private static func spent(_ credits: ExtraUsageCredits) -> String? {
        guard let used = credits.used, used > 0, let text = amount(used, credits.currency) else {
            return nil
        }
        let start = "Spent this billing period: \(text)"
        guard let limit = credits.limit, let limitText = amount(limit, credits.currency),
            let left = amount(max(0, limit - used), credits.currency)
        else { return start }
        return "\(start) of \(limitText), \(left) left"
    }

    // An amount as money, or nil for one that Bifrost can't show. This is the only place that
    // knows the unit. Claude Code documents minor units of the currency (cents for USD) for the
    // same fields in its own report, but the endpoint itself has no documentation. Return nil here
    // to leave every amount out: nothing else depends on the unit.
    static func amount(_ reported: Double, _ currency: String?) -> String? {
        guard let code = currency?.uppercased(), Locale.commonISOCurrencyCodes.contains(code),
            (0..<1e12).contains(reported)
        else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "en_GB")
        formatter.currencyCode = code
        let money = Decimal(reported) / pow(Decimal(10), formatter.maximumFractionDigits)
        return formatter.string(from: money as NSDecimalNumber)
    }
}
