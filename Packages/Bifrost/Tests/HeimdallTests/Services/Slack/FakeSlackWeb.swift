import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// Slack's answers in the shapes Task 1's spike recorded, with a made-up workspace and fake tokens
// in the real tokens' forms, so nothing here is anyone's.
enum SlackFixtures {
    static let teamID = "T0EXAMPLE1"
    static let userID = "U0EXAMPLE1"
    static let teamName = "example-team"
    static let teamURL = "https://example-team.slack.com/"
    static let scopes = "channels:history,channels:read,users:read"
    // The fake tokens are split so GitHub's secret scanning doesn't take them for real ones.
    static let access = ["xoxe.xox" + "p-1-testaccessone", "xoxe.xox" + "p-1-testaccesstwo",
        "xoxe.xox" + "p-1-testaccessthree", "xoxe.xox" + "p-1-testaccessfour"]
    static let refresh = ["xox" + "e-1-testrefreshone", "xox" + "e-1-testrefreshtwo",
        "xox" + "e-1-testrefreshthree", "xox" + "e-1-testrefreshfour"]
    static let botToken = "xox" + "b-1-testbottoken"

    // The exchange's answer: the user's tokens under authed_user, and a bot token at the top level
    // only when asked for.
    static func grant(
        _ pair: Int = 0, scope: String = scopes, expiresIn: Int = 43_199, bot: String? = nil,
        team: String = teamID, name: String = teamName
    ) -> Data {
        let top = bot.map { #""access_token":"\#($0)","token_type":"bot","# } ?? ""
        return Data(
            """
            {"ok":true,"app_id":"A0EXAMPLE1","enterprise":null,"is_enterprise_install":false,\(top)
            "team":{"id":"\(team)","name":"\(name)"},
            "authed_user":{"id":"\(userID)","scope":"\(scope)","access_token":"\(access[pair])",
            "token_type":"user","refresh_token":"\(refresh[pair])","expires_in":\(expiresIn)}}
            """.utf8)
    }

    // A refresh's answer, everything at the top level and identify added to the scope.
    static func refreshed(
        _ pair: Int, expiresIn: Int = 43_200, scope: String = "identify,\(scopes)"
    ) -> Data {
        Data(
            """
            {"ok":true,"access_token":"\(access[pair])","refresh_token":"\(refresh[pair])",
            "expires_in":\(expiresIn),"token_type":"user","scope":"\(scope)",
            "user_id":"\(userID)","team":{"id":"\(teamID)","name":"\(teamName)"},
            "app_id":"A0EXAMPLE1","enterprise":null,"is_enterprise_install":false}
            """.utf8)
    }

    static let authTest = Data(
        """
        {"ok":true,"url":"\(teamURL)","team":"\(teamName)","user":"example-user",
        "team_id":"\(teamID)","user_id":"\(userID)","is_enterprise_install":false,
        "expires_in":43199}
        """.utf8)

    static let revoked = Data(#"{"ok":true,"revoked":true}"#.utf8)

    static func error(_ code: String) -> Data {
        Data(#"{"ok":false,"error":"\#(code)"}"#.utf8)
    }

    // The keychain item of a pair, as the account writes it.
    static func item(_ pair: Int, expiresAt: Date, teamID: String = teamID) -> Data {
        let ms = Int64((expiresAt.timeIntervalSince1970 * 1000).rounded(.down))
        let text =
            #"{"access":"\#(access[pair])","expiresAt":\#(ms),"#
            + #""refresh":"\#(refresh[pair])","teamID":"\#(teamID)"}"#
        return Data(text.utf8)
    }
}

// One request the fake got: the method, the form's names in order with its values, the token it
// went with, and when on the test's clock it came, for a fake that has one.
struct SlackWebCall: Sendable, Equatable {
    let method: SlackMethod
    let names: [String]
    let args: [String: String]
    let token: String?
    let at: Duration?
}

// Slack for the tests: it answers each method from a queue the test fills, then from a standing
// answer the test sets, then from a default (the first grant, auth.test's answer and a good
// revoke), records every call with the time on the clock it's given, and can hold a method's
// calls at a gate.
final class FakeSlackWeb: SlackWeb {
    private struct State {
        var queued: [SlackMethod: [SlackReply]] = [:]
        var standing: [SlackMethod: SlackReply] = [:]
        var calls: [SlackWebCall] = []
        var gates: [SlackMethod: TestGate] = [:]
    }

    private let state = Mutex(State())
    private let clock: ManualClock?

    init(clock: ManualClock? = nil) {
        self.clock = clock
    }

    var calls: [SlackWebCall] { state.withLock { $0.calls } }

    func calls(_ method: SlackMethod) -> [SlackWebCall] { calls.filter { $0.method == method } }

    // The method's next calls answer with these, in order.
    func answer(_ method: SlackMethod, _ replies: SlackReply...) {
        state.withLock { $0.queued[method, default: []] += replies }
    }

    // The method's calls answer with this once its queue is empty.
    func always(_ method: SlackMethod, _ reply: SlackReply) {
        state.withLock { $0.standing[method] = reply }
    }

    // The method's calls wait at the gate before they answer.
    func hold(_ method: SlackMethod, at gate: TestGate) {
        state.withLock { $0.gates[method] = gate }
    }

    func call(_ method: SlackMethod, _ args: [(String, String)], token: String?) async
        -> SlackReply
    {
        let at = clock?.now.offset
        let (reply, gate) = state.withLock { s -> (SlackReply, TestGate?) in
            s.calls.append(
                SlackWebCall(
                    method: method, names: args.map(\.0),
                    args: Dictionary(args, uniquingKeysWith: { first, _ in first }),
                    token: token, at: at))
            if var queue = s.queued[method], !queue.isEmpty {
                let reply = queue.removeFirst()
                s.queued[method] = queue
                return (reply, s.gates[method])
            }
            return (s.standing[method] ?? Self.fallback(method), s.gates[method])
        }
        await gate?.pass()
        return reply
    }

    private static func fallback(_ method: SlackMethod) -> SlackReply {
        switch method {
        case .oauthAccess: .body(SlackFixtures.grant())
        case .authTest: .body(SlackFixtures.authTest)
        case .authRevoke: .body(SlackFixtures.revoked)
        default: .failed(404)
        }
    }
}

// Waits, up to the tests' limit, until the reader has no worker and runs no fetch, so whatever a
// clock move woke has made its call by then. False, with an issue, at the limit.
@MainActor
func readerSettles(
    _ reader: SlackReader, sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
    let end = ContinuousClock.now + testWaitLimit
    while ContinuousClock.now < end {
        if await reader.isIdle { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    if await reader.isIdle { return true }
    Issue.record(
        "The reader was still busy after \(testWaitLimit).", sourceLocation: sourceLocation)
    return false
}

// What the reader reads, in Slack's documented shapes for an ordinary message, a thread and a 429
// (the spike saw none of these), and the shapes the spike recorded for the channel list,
// conversations.info and users.info. Every name and text is made up.
extension SlackFixtures {
    static let channel = "C0EXAMPLE01"
    static let otherChannel = "C0EXAMPLE02"
    static let author = "U0EXAMPLE2"

    // A ts n seconds into the test's day, which sorts as Slack's do.
    static func ts(_ n: Int) -> String {
        String(format: "1800000%03d.000100", n)
    }

    // An ordinary message, as conversations.history gives it.
    static func message(
        _ n: Int, text: String? = nil, user: String = author, replies: Int = 0,
        thread: String? = nil, edited: Bool = false, subtype: String? = nil
    ) -> [String: Any] {
        var object: [String: Any] = [
            "type": "message", "user": user, "text": text ?? "Message \(n) in the channel.",
            "ts": ts(n), "client_msg_id": "00000000-0000-0000-0000-\(String(format: "%012d", n))",
            "team": teamID,
            "blocks": [["type": "rich_text", "block_id": "b\(n)", "elements": []]],
        ]
        if let subtype { object["subtype"] = subtype }
        if replies > 0 || thread != nil {
            object["thread_ts"] = thread ?? ts(n)
        }
        if replies > 0 {
            object["reply_count"] = replies
            object["reply_users_count"] = 1
            object["latest_reply"] = ts(n + replies)
            object["reply_users"] = [user]
            object["is_locked"] = false
            object["subscribed"] = false
        }
        if edited { object["edited"] = ["user": user, "ts": ts(n + 1)] }
        return object
    }

    // A page of conversations.history or conversations.replies, with Slack's cursor when it has
    // more, and no response_metadata when it hasn't, as the spike saw.
    static func page(_ messages: [[String: Any]], more cursor: String? = nil) -> SlackReply {
        var object: [String: Any] = [
            "ok": true, "messages": messages, "has_more": cursor != nil, "pin_count": 0,
            "channel_actions_ts": NSNull(), "channel_actions_count": 0,
        ]
        if let cursor { object["response_metadata"] = ["next_cursor": cursor] }
        return json(object)
    }

    // The newest first, n of them, from ts(from) down.
    static func messages(_ count: Int, from newest: Int) -> [[String: Any]] {
        (0..<count).map { message(newest - $0) }
    }

    // One channel as conversations.list and conversations.info give it.
    static func channelObject(
        _ id: String, name: String, isPrivate: Bool = false, flag: String? = nil
    ) -> [String: Any] {
        var object: [String: Any] = [
            "id": id, "name": name, "name_normalized": name, "created": 1_700_000_000,
            "creator": userID, "updated": 1_700_000_000_000, "unlinked": 0,
            "context_team_id": teamID, "num_members": 3, "is_archived": false,
            "is_channel": true, "is_general": false, "is_group": false, "is_im": false,
            "is_mpim": false, "is_private": isPrivate, "is_member": true, "is_shared": false,
            "is_ext_shared": false, "is_org_shared": false, "is_pending_ext_shared": false,
            "topic": ["value": "", "creator": "", "last_set": 0],
            "purpose": ["value": "", "creator": "", "last_set": 0],
            "properties": ["use_case": "other"], "previous_names": [], "pending_shared": [],
            "pending_connected_team_ids": [], "shared_team_ids": [teamID],
            "parent_conversation": NSNull(),
        ]
        if let flag { object[flag] = true }
        return object
    }

    static func list(_ channels: [[String: Any]], next cursor: String = "") -> SlackReply {
        json([
            "ok": true, "channels": channels, "response_metadata": ["next_cursor": cursor],
        ])
    }

    static func info(_ channel: [String: Any]) -> SlackReply {
        var object = channel
        object["last_read"] = "0000000000.000000"
        return json(["ok": true, "channel": object])
    }

    // users.info for a user with these names; an empty one is left as Slack leaves it.
    static func user(_ id: String, display: String, real: String = "", name: String = "user")
        -> SlackReply
    {
        json([
            "ok": true,
            "user": [
                "id": id, "team_id": teamID, "name": name, "real_name": real, "deleted": false,
                "color": "9f69e7", "tz": "Europe/London", "tz_label": "Greenwich Mean Time",
                "tz_offset": 0, "updated": 1_700_000_000, "is_admin": false, "is_bot": false,
                "has_2fa": false,
                "profile": [
                    "display_name": display, "display_name_normalized": display,
                    "real_name": real, "real_name_normalized": real, "first_name": "",
                    "last_name": "", "title": "", "phone": "", "skype": "", "team": teamID,
                    "avatar_hash": "0", "image_24": "https://example.com/24.png",
                ],
            ],
        ])
    }

    static func failure(_ code: String) -> SlackReply { .body(error(code)) }

    private static func json(_ object: [String: Any]) -> SlackReply {
        .body((try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
