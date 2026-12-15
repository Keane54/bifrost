// How fast the reader may ask Slack, and how much at a time. Slack's limits are per method per
// workspace per app, so every Bifrost user in a workspace shares them, and Retry-After is the real
// governor: the budget only keeps Bifrost from asking early. Bifrost's own app is unlisted until
// it's on the Slack Marketplace, so Slack gives it one history or replies call a minute with 15
// messages, while a user's own app (Task 12) keeps Slack's usual limits.
package struct SlackBudget: Sendable, Equatable {
    // The least time between two calls of a method. A method that isn't here isn't queued.
    package let spacing: [SlackMethod: Duration]
    // The messages one history or replies call asks for.
    package let historyLimit: Int
    // How long a channel or thread read counts as fresh, so an ask in that time is answered
    // from memory without a call.
    package let fresh: Duration

    package init(spacing: [SlackMethod: Duration], historyLimit: Int, fresh: Duration) {
        self.spacing = spacing
        self.historyLimit = historyLimit
        self.fresh = fresh
    }

    // The calls that don't read messages have the same limits for every app.
    private static let others: [SlackMethod: Duration] = [
        .conversationsList: .seconds(3), .conversationsInfo: .milliseconds(1_200),
        .usersInfo: .milliseconds(600),
    ]

    package static let unlisted = SlackBudget(
        spacing: others.merging(
            [.conversationsHistory: .seconds(60), .conversationsReplies: .seconds(60)],
            uniquingKeysWith: { $1 }),
        historyLimit: 15, fresh: .seconds(60))

    package static let ownApp = SlackBudget(
        spacing: others.merging(
            [
                .conversationsHistory: .milliseconds(1_200),
                .conversationsReplies: .milliseconds(1_200),
            ], uniquingKeysWith: { $1 }),
        historyLimit: 100, fresh: .seconds(10))
}
