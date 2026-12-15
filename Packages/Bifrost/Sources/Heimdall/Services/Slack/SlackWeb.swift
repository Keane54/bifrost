import BifrostFoundation
import Foundation

// The eight Web API methods Bifrost calls, and nothing else. None of them can post, and none reads
// a direct message, as the scopes don't allow it.
package enum SlackMethod: String, Sendable, CaseIterable {
    case oauthAccess = "oauth.v2.access"
    case authTest = "auth.test"
    case authRevoke = "auth.revoke"
    case conversationsList = "conversations.list"
    case conversationsInfo = "conversations.info"
    case conversationsHistory = "conversations.history"
    case conversationsReplies = "conversations.replies"
    case usersInfo = "users.info"
}

// How one call ended: Slack's answer, a 429 with how long Slack asked Bifrost to wait, no answer
// at all, an answer over the cap, or another HTTP status. A body can still hold ok: false.
package enum SlackReply: Sendable, Equatable {
    case body(Data)
    case rateLimited(Duration)
    case offline
    case tooLarge
    case failed(Int)
}

// The way to Slack, so everything above it can be tested with a fake that never reaches it.
package protocol SlackWeb: Sendable {
    func call(_ method: SlackMethod, _ args: [(String, String)], token: String?) async
        -> SlackReply
}

// Slack over HTTPS through GuardedGet: every call is a form POST to https://slack.com/api/<method>,
// so the arguments never go in a URL, and the token only ever goes in the Authorization header.
// A redirect is refused. The exchange and the refresh go with no token, as their form carries
// what Slack needs, and never a client secret, which Bifrost doesn't have.
package struct SlackHTTP: SlackWeb {
    // A call gets 30 seconds, and an answer of more than 4 MiB is refused, which is far above the
    // largest page Bifrost asks for.
    static let timeout = Duration.seconds(30)
    static let maxBytes = 4 << 20
    // What a 429 with no usable Retry-After waits for.
    static let defaultWait = Duration.seconds(60)

    private let get: GuardedGet

    package init(get: GuardedGet) {
        self.get = get
    }

    package func call(_ method: SlackMethod, _ args: [(String, String)], token: String?) async
        -> SlackReply
    {
        guard let url = URL(string: "https://slack.com/api/\(method.rawValue)") else {
            return .failed(0)
        }
        var headers = ["Accept": "application/json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        guard
            let answer = await get.post(
                url, form: args, headers: headers, timeout: Self.timeout, maxBytes: Self.maxBytes)
        else { return .offline }
        if answer.status == 429 { return .rateLimited(answer.retryAfter ?? Self.defaultWait) }
        if answer.tooLarge { return .tooLarge }
        guard answer.isSuccess, let body = answer.body else { return .failed(answer.status) }
        return .body(body)
    }
}
