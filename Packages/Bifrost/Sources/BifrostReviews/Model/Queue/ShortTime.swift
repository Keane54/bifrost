// When something happened, as briefly as the review window says it: "Just now", "40m ago",
// "3h ago", "3d ago", and a date after a week.
import Foundation

package enum ShortTime {
    package static func text(_ time: Date, now: Date, zone: TimeZone = .current) -> String {
        let seconds = Int(now.timeIntervalSince(time))
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        if seconds < 7 * 86_400 { return "\(seconds / 86_400)d ago" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // The app's own texts are English, so the month is too.
        var style = Date.FormatStyle(
            locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: zone
        ).day().month(.wide)
        if calendar.component(.year, from: time) != calendar.component(.year, from: now) {
            style = style.year()
        }
        return time.formatted(style)
    }
}
