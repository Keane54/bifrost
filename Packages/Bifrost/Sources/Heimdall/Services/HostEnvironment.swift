import Foundation

// The locale and time zone a module runs in. The host starts with an empty environment and its
// sandbox keeps preferences out, so it has neither until the code line brings them.
package struct HostEnvironment: Sendable, Equatable {
    package var locale: String
    package var timeZone: String

    package init(locale: String, timeZone: String) {
        self.locale = locale
        self.timeZone = timeZone
    }

    // The user's own, as a BCP 47 tag and a time zone identifier.
    package static var current: HostEnvironment {
        HostEnvironment(
            locale: Locale.current.identifier(.bcp47), timeZone: TimeZone.current.identifier)
    }
}
