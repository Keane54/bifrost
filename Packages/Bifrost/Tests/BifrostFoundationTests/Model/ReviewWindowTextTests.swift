import BifrostTestSupport
import Testing

@testable import BifrostFoundation

@Suite("review window texts")
struct ReviewWindowTextTests {
    @Test(arguments: [
        ("Make refunds safe", "Make refunds safe"),
        ("Exactly thirty characters here", "Exactly thirty characters here"),
        (
            "Make refunds safe to retry, so nobody pays twice",
            "Make refunds safe to retry, so\u{2026}"
        ),
        // On a space and on a comma, which don't come before the dots.
        ("Keep the collection point for a while", "Keep the collection point for\u{2026}"),
        ("Keep a list of open refunds, , and more", "Keep a list of open refunds\u{2026}"),
        // One emoji is one character, however many parts it has.
        (
            "Let a customer pick a family 👨‍👩‍👧‍👦 plan",
            "Let a customer pick a family 👨‍👩‍👧‍👦\u{2026}"
        ),
        (" Two\nlines ", "Two lines"),
        ("(((((((((((((((((((((((((((((((((((", "((((((((((((((((((((((((((((((\u{2026}"),
    ])
    func theDockGetsTheFirstWords(_ title: String, _ start: String) {
        expectEqual(ReviewWindowText.title(title, number: "repo #1"), "PR Workspace - \(start)")
    }

    @Test func withoutATitleItHasTheNumber() {
        expectEqual(
            ReviewWindowText.title(nil, number: "checkout-api #1284"),
            "PR Workspace - checkout-api #1284")
        expectEqual(ReviewWindowText.title(nil, number: nil), "PR Workspace")
    }
}
