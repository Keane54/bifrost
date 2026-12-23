// The Event log's record of a turn that ended with an error, from the kind of error that the hook
// StopFailure names.
import BifrostFoundation

extension LogTask {
    static func turn(_ session: String) -> LogTask {
        LogTask(.sessions, "Running a turn", about: .session(session))
    }
}

extension LogRecord {
    static func failedTurn(_ session: String, _ error: String?) -> LogRecord {
        let (why, next) = turnError(error)
        // A known error is one of the service or the account, except for an answer that's too long.
        let fault: LogFault? =
            why == nil ? nil : error == "max_output_tokens" ? .agent : .outside
        return LogRecord(
            .turn(session), fault: fault, "The agent's turn ended with an error.", why: why,
            next: next, detail: error)
    }

    // An error that isn't known here shows as it came, in the detail.
    private static func turnError(_ error: String?) -> (why: String?, next: String?) {
        switch error {
        case "rate_limit":
            ("You've reached a usage limit.", "Send your message again once it resets.")
        case "overloaded", "server_error":
            ("The agent's service had a problem.", "Send your message again in a moment.")
        case "authentication_failed", "oauth_org_not_allowed":
            ("The agent isn't signed in.", "Sign in again in the session with /login.")
        case "account_on_hold", "billing_error":
            ("There's a problem with the account or its payment.", "Look at the account's billing.")
        case "cloud_credential_error":
            ("The credentials of your cloud account didn't work.", "Sign in to it again.")
        case "model_not_found":
            ("The model isn't there, or your account can't use it.", "Pick another model.")
        case "invalid_request": ("The service didn't take the request.", nil)
        case "max_output_tokens":
            ("The answer was longer than the model allows.", "Ask for it in smaller parts.")
        default: (nil, nil)
        }
    }
}
