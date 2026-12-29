import BifrostFoundation
import BifrostSessions
import Foundation

// The colour band of the context bar.
package enum ContextBand: String, Sendable {
    case low, mid, high
}

// The tone of a state label.
package enum Tone: String, Sendable {
    // new is a response that nobody has opened yet.
    case active, new, red, dim, parked
}

// The texts and the tones of a session, wherever it shows.
package enum OverviewFormat {
    // The last two parts of the repository path (repoPath). The root folder gives "/".
    package static func projectLabel(_ cwd: String) -> String {
        let parts = repoPath(cwd).unicodeScalars.split(separator: "/")
        guard !parts.isEmpty else { return cwd.isEmpty ? "" : "/" }
        return parts.suffix(2).map { String($0) }.joined(separator: "/")
    }

    // The last part of the repository path, where there's no room for two.
    package static func projectName(_ cwd: String) -> String {
        projectLabel(cwd).split(separator: "/").last.map(String.init) ?? projectLabel(cwd)
    }

    // The cost from Claude Code is a simulated cost: the token counts times the public API
    // prices, which it gives in US dollars. So the text starts with the mark "≈", as the status
    // line of the user does (user decision, 2026-11-10). A cost above 0 and below one cent gives
    // "<$0.01" with no mark: the "<" already shows that the value is not exact. A value that is
    // not finite gives no text.
    package static func cost(_ usd: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let usd, usd.isFinite else { return "" }
        let below = usd > 0 && usd < 0.01
        let amount = below ? Decimal(1) / 100 : Decimal(usd)
        return (below ? "<" : "≈") + MoneyText.text(amount, currency: "USD", locale: locale)
    }

    // The percent as a whole number. A half rounds up.
    package static func percent(_ p: Double?) -> String {
        guard let p, p.isFinite else { return "" }
        let whole = roundHalfUp(p)
        return (Int(exactly: whole).map(String.init) ?? "\(whole)") + "%"
    }

    // The same without its sign, or nil when it isn't known.
    package static func wholePercent(_ p: Double?) -> Int? {
        p.flatMap { $0.isFinite ? Int(exactly: roundHalfUp($0)) : nil }
    }

    // The fill of the context bar, from 0 to 100. A value that is not finite gives an empty bar.
    package static func barFill(_ p: Double?) -> Double {
        guard let p, p.isFinite else { return 0 }
        return min(100, max(0, p))
    }

    // The band of the context bar: low below 40, mid from 40 to below 70, high from 70. A value
    // that is not finite has no band.
    package static func contextBand(_ p: Double?) -> ContextBand? {
        guard let p, p.isFinite else { return nil }
        if p < 40 { return .low }
        return p < 70 ? .mid : .high
    }

    // The band of the percent that the cell shows. The text rounds the percent to a whole
    // number, so the band uses that number: 39.6 shows 40% with the mid band.
    package static func shownContextBand(_ p: Double?) -> ContextBand? {
        guard let p, p.isFinite else { return nil }
        return contextBand(roundHalfUp(p))
    }

    // Red for an error and for what the session asks. A response stays as it is however long it
    // waits.
    package static func stateTone(_ row: SessionRow) -> Tone {
        switch row.state {
        case .error: .red
        case .needsYou: row.asks ? .red : row.group == .newResponse ? .new : .active
        case .working: .active
        case .idle: .dim
        case .parked: .parked
        }
    }

    // How long ago that was, in one unit: "now", "34 min", "4 h", "3 d".
    package static func age(_ since: Int, now: Int) -> String {
        let minutes = gone(since, now) / 60_000
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 24 * 60 ? "\(minutes / 60) h" : "\(minutes / (24 * 60)) d"
    }

    // The time until the age says something else, an hour at most.
    package static func ageStep(_ since: Int, now: Int) -> Duration {
        let gone = gone(since, now)
        let unit = gone < 3_600_000 ? 60_000 : 3_600_000
        return .milliseconds(unit - gone % unit)
    }

    // MARK: - Helpers

    // A time after now, or one so wild that the difference is no number, counts as now.
    private static func gone(_ since: Int, _ now: Int) -> Int {
        let (gone, isWild) = now.subtractingReportingOverflow(since)
        return isWild ? 0 : max(0, gone)
    }

    // The nearest whole number. A half rounds up, also below zero: -2.5 gives -2.
    private static func roundHalfUp(_ value: Double) -> Double {
        let down = value.rounded(.down)
        return value - down >= 0.5 ? down + 1 : down
    }
}
