import Foundation

// Every amount of money in the app, in its own currency and the way the person's region writes it,
// so a euro is "€1.50" in one region and "1,50 €" in another. Only US dollars always have a plain
// "$", as nearly every amount is in them. Other dollars keep what their region calls them, and
// Bifrost never converts an amount or gives it another currency's sign.
package enum MoneyText {
    package static func text(
        _ amount: Decimal, currency: String, locale: Locale = .autoupdatingCurrent
    ) -> String {
        amount.formatted(
            .currency(code: currency).presentation(currency == "USD" ? .narrow : .standard)
                .rounded(rule: .toNearestOrAwayFromZero).locale(locale))
    }
}
