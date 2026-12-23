import Foundation

// Every amount of money in the app, in its own currency and the way the person's region writes it,
// so US dollars are "$1.50" in one region and "US$1.50" in another. Bifrost never converts an
// amount or gives it another currency's sign.
package enum MoneyText {
    package static func text(
        _ amount: Decimal, currency: String, locale: Locale = .autoupdatingCurrent
    ) -> String {
        amount.formatted(
            .currency(code: currency).rounded(rule: .toNearestOrAwayFromZero).locale(locale))
    }
}
