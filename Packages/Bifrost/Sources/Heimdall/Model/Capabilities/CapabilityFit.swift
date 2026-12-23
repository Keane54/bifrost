import BifrostModuleHostCore

// The cuts a capability's generated serve hands a big answer to, by the name its spec gives in
// "fit", so the answer fits the host's line rather than being refused as too large. Each measures
// every row it keeps, and a module can ask up to callsPerSecond times a second, so each runs off
// the main actor.
package enum CapabilityFit {
    // sessions.list's rows in the order the service gives them, newest first, cut to
    // SessionSummary.listRows and listBytes.
    @concurrent
    package static func sessions(_ rows: [Session]) async -> WireValue {
        SessionSummary.fitted(rows)
    }

    // slack.history's page, keeping the newest messages that fit.
    @concurrent
    package static func history(_ page: SlackPage) async -> WireValue {
        page.fitted(thread: false)
    }

    // slack.thread's page, keeping the parent and then the newest replies that fit.
    @concurrent
    package static func thread(_ page: SlackPage) async -> WireValue {
        page.fitted(thread: true)
    }
}
