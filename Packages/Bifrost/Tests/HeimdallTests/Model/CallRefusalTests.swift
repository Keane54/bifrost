import BifrostModuleHostCore
import BifrostTestSupport
import Testing

@testable import Heimdall

// The refusals a module's call can get, whose codes authors can rely on.

@Suite("Call refusals")
struct CallRefusalTests {
    @Test func eachRefusalHasItsCodeAndMessage() {
        let rows: [(CallRefusal, String, String)] = [
            (.moduleOff, "module-off", "This module has been turned off or removed."),
            (
                .notAllowed, "not-allowed",
                "This module doesn't have the permission this call needs."
            ),
            (.unknownCall, "unknown-call", "Bifrost doesn't know this call."),
            (.badInput, "bad-input", "This call's args aren't in the shape it needs."),
            (
                .tooFast, "too-fast",
                "This module is making calls too quickly, so wait a moment and try again."
            ),
            (.storageFull, "storage-full", "This module's storage can't go over 1 MB."),
            (.callFailed, "call-failed", "Bifrost couldn't finish this call, so try again later."),
            (
                .jobCapReached, "job-cap-reached",
                "This module has used all its module jobs for today."
            ),
            (.bifrostJobCapReached, "bifrost-job-cap-reached", "Daily module job cap reached."),
            (.jobCancelled, "job-cancelled", "This module job was cancelled before it finished."),
            (
                .jobTimedOut, "job-timed-out",
                "This module job took longer than 2 minutes, so Bifrost stopped it."
            ),
            (.jobFailed, "job-failed", "This module job didn't give an answer."),
            (.jobNotJSON, "job-not-json", "This module job's answer wasn't one JSON value."),
            (
                .discussOpen, "discuss-open",
                "Bifrost is already showing a request, so wait until it's closed."
            ),
            (.discussTooSoon, "discuss-too-soon", "Wait a moment before you ask again."),
            (
                .notAvailableYet, "not-available-yet",
                "This call isn't available in this version of Bifrost."
            ),
            (.noSampleData, "no-sample-data", "sample-data.json has no answer for this call."),
            (
                .slackNotConnected, "slack-not-connected",
                "Slack isn't connected, so ask the user to connect it in Settings > Modules."
            ),
            (
                .channelNotChosen, "channel-not-chosen",
                "The user hasn't chosen this channel for this module."
            ),
            (
                .channelNotReadable, "channel-not-readable",
                "This channel is no longer accessible."
            ),
        ]
        expectEqual(CallRefusal.allCases, rows.map { $0.0 })
        for (refusal, code, message) in rows {
            expectEqual(refusal.code, code)
            expectEqual(refusal.message, message)
            expectEqual(refusal.outcome, .refused(code: code, message: message))
        }
        expectEqual(CallRefusal.notAvailableYet.code, UnavailableCalls.code)
        expectEqual(CallRefusal.notAvailableYet.message, UnavailableCalls.message)
    }

    // No code is used twice, none clashes with the host's own, and each is lower case words
    // joined by hyphens.
    @Test func codesAreUniqueAndKebabCase() {
        let codes = CallRefusal.allCases.map(\.code)
        expectEqual(Set(codes).count, codes.count)
        let hostCodes: Set<String> = ["too-many-calls", "call-too-large", "bad-call", "bad-answer"]
        #expect(Set(codes).isDisjoint(with: hostCodes))
        for code in codes {
            #expect(code.wholeMatch(of: /[a-z]+(-[a-z]+)*/) != nil, "\(code)")
        }
    }
}
