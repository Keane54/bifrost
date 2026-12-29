// The heading that a session is under in the Overview and in the Fixed layout
// (docs/behaviour/overview.md, "The groups"). Every session is under exactly one, in this order.
package enum SessionGroup: String, Sendable, CaseIterable {
    case attention, error, newResponse, working, idle, dismissed, parked

    // What a single session under New responses has.
    package static let newResponseState = "New response"

    // Decided by the user on 28 December 2026.
    package var title: String {
        switch self {
        case .attention: "Needs attention"
        case .error: "Errors"
        case .newResponse: "New responses"
        case .working: "Working"
        case .idle: "Idle"
        case .dismissed: "Dismissed"
        case .parked: "Parked"
        }
    }
}

extension SessionRow {
    // True while the session waits for an answer or an approval, dismissed or not.
    package var asks: Bool {
        switch activity.state {
        case .question, .approval: true
        case nil: alert.blocksPrompt
        default: false
        }
    }

    // True also for a session that went away in the middle of a turn, which the list has as parked.
    package var hasError: Bool { state == .error || activity.state == .error }

    package var group: SessionGroup {
        if asks || hasError { return isDismissed ? .dismissed : asks ? .attention : .error }
        switch (state, activity.state) {
        case (.parked, _): return .parked
        // It has a box as well, but it goes on by itself.
        case (.working, _), (_, .waitingForAgents?): return .working
        case (.needsYou, _): return .newResponse
        case (.idle, _), (.error, _): return .idle
        }
    }

    // What somebody can do about it without opening the session: Dismiss for a question, an
    // approval or an error, Mark as read for a new response, and what takes each of them back. A
    // response is never dismissed and nothing else is ever read, so reading one can't hide a
    // question that came in just then.
    package var attentionAction: ActionID? {
        switch group {
        case .attention, .error: .dismiss
        case .dismissed: .restore
        case .newResponse: .markRead
        case .idle: hasReadResponse ? .markUnread : nil
        case .working, .parked: nil
        }
    }

    // Somebody has read one, or its text is known. A turn that was stopped has none.
    private var hasReadResponse: Bool {
        !prSession && activity.state != .interrupted
            && (readSince != nil || activity.lastResponse != nil)
    }
}
