import BifrostModuleHostCore

// Why Heimdall turned a module's call down. The codes are stable, so an author can branch on
// them, and the message is for the author reading their console. The host's own refusals
// (too-many-calls, call-too-large, bad-call and bad-answer) stay where 1A put them.
package enum CallRefusal: String, Error, Sendable, Equatable, CaseIterable {
    case moduleOff = "module-off"
    case notAllowed = "not-allowed"
    case unknownCall = "unknown-call"
    case badInput = "bad-input"
    case tooFast = "too-fast"
    case storageFull = "storage-full"
    case callFailed = "call-failed"
    case jobCapReached = "job-cap-reached"
    // A job past the day's cap for all modules, which the user sets in Settings > Modules, so a
    // module can tell it from its own cap.
    case bifrostJobCapReached = "bifrost-job-cap-reached"
    case jobCancelled = "job-cancelled"
    case jobTimedOut = "job-timed-out"
    case jobFailed = "job-failed"
    case jobNotJSON = "job-not-json"
    case discussOpen = "discuss-open"
    case discussTooSoon = "discuss-too-soon"
    case notAvailableYet = "not-available-yet"
    // A dev module in sample mode made a call its sample-data.json has no answer for.
    case noSampleData = "no-sample-data"
    // A Slack call while Slack isn't connected, or once Slack has signed Bifrost out.
    case slackNotConnected = "slack-not-connected"
    // A Slack call for a channel the user hasn't chosen for this module.
    case channelNotChosen = "channel-not-chosen"

    package var code: String { rawValue }

    // The texts the user approved with the mockup on 2026-12-01, apart from not-available-yet,
    // which keeps the one approved in 1A, discuss-too-soon, approved on 2026-12-03 once the wait
    // could double up to five minutes, no-sample-data, approved on 2026-12-07, the two Slack
    // ones, approved with the plan on 2026-12-09, and bifrost-job-cap-reached, approved on
    // 2026-12-16.
    package var message: String {
        switch self {
        case .moduleOff: "This module has been turned off or removed."
        case .notAllowed: "This module doesn't have the permission this call needs."
        case .unknownCall: "Bifrost doesn't know this call."
        case .badInput: "This call's args aren't in the shape it needs."
        case .tooFast: "This module is making calls too quickly, so wait a moment and try again."
        case .storageFull: "This module's storage can't go over 1 MB."
        case .callFailed: "Bifrost couldn't finish this call, so try again later."
        case .jobCapReached: "This module has used all its module jobs for today."
        case .bifrostJobCapReached: "Daily module job cap reached."
        case .jobCancelled: "This module job was cancelled before it finished."
        case .jobTimedOut: "This module job took longer than 2 minutes, so Bifrost stopped it."
        case .jobFailed: "This module job didn't give an answer."
        case .jobNotJSON: "This module job's answer wasn't one JSON value."
        case .discussOpen: "Bifrost is already showing a request, so wait until it's closed."
        case .discussTooSoon: "Wait a moment before you ask again."
        case .notAvailableYet: UnavailableCalls.message
        case .noSampleData: "sample-data.json has no answer for this call."
        case .slackNotConnected:
            "Slack isn't connected, so ask the user to connect it in Settings > Modules."
        case .channelNotChosen: "The user hasn't chosen this channel for this module."
        }
    }

    // What the module gets back in place of an answer.
    package var outcome: CallOutcome { .refused(code: code, message: message) }
}
