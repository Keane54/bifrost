import BifrostModuleHostCore

// Answers a module's calls. The runtime runs each answer in its own task, so a slow one holds up
// nothing but that call, except that it hands over the storage calls one at a time, in the order
// they came. When the run ends the task is cancelled, and a router must then return promptly, as
// the run waits for every call task before it ends.
package protocol CallRouter: Sendable {
    func answer(name: String, args: WireValue) async -> CallOutcome
}

extension CallOutcome {
    // What the module gets in place of an answer whose line the host wouldn't take.
    package static let tooLarge = CallOutcome.refused(
        code: "call-too-large",
        message: "The answer to this call is too large to send to the module.")

    // What the module gets in place of an answer that has no JSON form.
    package static let badAnswer = CallOutcome.refused(
        code: "bad-answer", message: "The answer to this call couldn't be sent to the module.")
}

// The router of a Bifrost with no services for modules yet, which turns every call down with the
// same refusal.
package struct UnavailableCalls: CallRouter {
    package static let code = "not-available-yet"
    package static let message = "This call isn't available in this version of Bifrost."

    package init() {}

    package func answer(name: String, args: WireValue) async -> CallOutcome {
        .refused(code: Self.code, message: Self.message)
    }
}
