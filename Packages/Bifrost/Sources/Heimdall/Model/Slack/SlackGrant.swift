import Foundation

// What Slack gives Bifrost for a sign-in and a refresh, read from the answers Task 1's spike
// recorded. The tokens are a rotating pair: an access token of the form xoxe.xoxp- that lasts
// about 12 hours, and a refresh token of the form xoxe-1- that gets a new pair. Neither ever
// shows in a description, a mirror or a log line.

// Why something to do with Slack didn't work.
package enum SlackProblem: Error, Sendable, Equatable {
    // Slack isn't connected.
    case notConnected
    // Slack has signed Bifrost out, so the user needs to connect again.
    case needsConnect
    // Slack couldn't be reached.
    case offline
    // Slack asked Bifrost to wait this long before asking again.
    case rateLimited(Duration)
    // Slack refused, with its error code.
    case slack(String)
    // Slack's answer wasn't one Bifrost understands.
    case badAnswer
    // The sign-in gave a token that never changes and no refresh token, as a Slack app with token
    // rotation off does.
    case noRotation
    // The keychain wouldn't read, write or delete the tokens.
    case keychain(KeychainProblem)
    // A thread a module asked for that isn't one the reader has seen in a message it holds, so
    // a module can't make it read whatever it names.
    case notSeen
    // The asking module's run stopped while the read waited for Slack's budget, so the reader
    // dropped it.
    case moduleStopped
    // The asking module lost the channel while the read waited for Slack's budget, so the reader
    // dropped it, even when the user ticked the channel again meanwhile.
    case channelLeft

    // The code a log line or a sign-in problem names: Slack's own, or one Bifrost makes up in
    // the same form.
    package var code: String {
        switch self {
        case .notConnected: "not_connected"
        case .needsConnect: "needs_connect"
        case .offline: "offline"
        case .rateLimited: "ratelimited"
        case .slack(let code): code
        case .badAnswer: "bad_answer"
        case .noRotation: "no_token_rotation"
        case .keychain: "keychain"
        case .notSeen: "not_seen"
        case .moduleStopped: "module_stopped"
        case .channelLeft: "channel_left"
        }
    }
}

// Slack's error codes that Bifrost acts on.
package enum SlackCodes {
    // A refresh answered with one of these means the sign-in has gone for good, so Bifrost
    // forgets it and asks the user to connect again. Anything else, such as ratelimited or a lost
    // connection, is worth trying again later with the same tokens.
    package static let refusedRefresh: Set<String> = [
        "invalid_refresh_token", "token_revoked", "token_expired", "invalid_auth",
        // The user's own app has been deleted at Slack, and its tokens with it.
        "invalid_client_id",
    ]
    // A call answered with one of these gets one refresh (SlackTokenSource.tokenFailed), which
    // then tells whether the whole sign-in has gone.
    package static let refreshAfter: Set<String> = [
        "token_expired", "invalid_auth", "token_revoked",
    ]
    // What Slack answers when it's down, slow or busy, or a page's cursor has run out, which says
    // nothing about whether Bifrost may still read the channel.
    private static let passing: Set<String> = [
        "internal_error", "fatal_error", "service_unavailable", "request_timeout", "ratelimited",
        "invalid_cursor",
    ]

    // What a read of a channel that a lookup didn't show is public gets, in the form of Slack's
    // own.
    static let notPublic = SlackProblem.slack("not_public")

    // True when the read failed as the channel's gone or isn't known to be public.
    static func isGone(_ problem: SlackProblem) -> Bool {
        problem == notPublic || problem == .slack("channel_not_found")
    }

    // True when a failed read of a channel means Slack won't give it to Bifrost, so what was read
    // before has to go. A code that isn't known counts, as keeping the messages of a channel that
    // has turned private is worse than reading one again.
    static func refuses(_ problem: SlackProblem) -> Bool {
        guard case .slack(let code) = problem else { return false }
        return !passing.contains(code) && !refreshAfter.contains(code)
            && !refusedRefresh.contains(code) && !code.hasPrefix("http_")
    }
}

// The pair of tokens and when the access token runs out. In the keychain and in Codable the time
// is whole milliseconds since 1970. Only Heimdall reads the tokens themselves.
package struct SlackTokens: Codable, Sendable, Equatable, Redacted {
    let access: String
    let refresh: String
    package let expiresAt: Date

    package init(access: String, refresh: String, expiresAt: Date) {
        self.access = access
        self.refresh = refresh
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case access, refresh, expiresAt
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        access = try container.decode(String.self, forKey: .access)
        refresh = try container.decode(String.self, forKey: .refresh)
        expiresAt = Date(milliseconds: try container.decode(Int64.self, forKey: .expiresAt))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(access, forKey: .access)
        try container.encode(refresh, forKey: .refresh)
        try container.encode(expiresAt.milliseconds, forKey: .expiresAt)
    }

    package var redactedName: String { "SlackTokens" }

    // The new pair from a refresh's answer, which has everything at the top level. Slack adds
    // identify to a refresh's scope though Bifrost never asks for it, so that's allowed on top of
    // the three, and anything else isn't.
    package static func refreshed(_ data: Data, now: Date) -> Result<SlackTokens, SlackProblem> {
        guard let answer = SlackAnswers.decode(RefreshAnswer.self, data) else {
            return .failure(.badAnswer)
        }
        guard answer.ok else { return .failure(.slack(SlackCode.clean(answer.error ?? ""))) }
        let allowed = Set(SlackApp.userScopes + ["identify"])
        guard let access = answer.accessToken, let refresh = answer.refreshToken,
            SlackAnswers.isToken(access), SlackAnswers.isToken(refresh),
            let expiresAt = SlackAnswers.expiry(answer.expiresIn, now: now),
            answer.tokenType == nil || answer.tokenType == "user",
            Set(SlackAnswers.scopes(answer.scope ?? "")).isSubset(of: allowed)
        else { return .failure(.badAnswer) }
        return .success(SlackTokens(access: access, refresh: refresh, expiresAt: expiresAt))
    }
}

// The workspace Bifrost is connected to, as slack.json keeps it. clientID is the user's own app's
// client ID, or nil for Bifrost's app, and connectedAt is whole milliseconds since 1970 in the
// file. teamURL is https under .slack.com with a trailing slash, or empty when Slack gave one
// that isn't, which only stops links to Slack messages.
package struct SlackConnection: Codable, Sendable, Equatable {
    package let teamID: String
    package let teamName: String
    package let teamURL: String
    package let userID: String
    package let clientID: String?
    package let connectedAt: Date

    package init(
        teamID: String, teamName: String, teamURL: String, userID: String, clientID: String?,
        connectedAt: Date
    ) {
        self.teamID = teamID
        self.teamName = teamName
        self.teamURL = Self.teamURL(teamURL) ?? ""
        self.userID = userID
        self.clientID = clientID
        self.connectedAt = connectedAt
    }

    private enum CodingKeys: String, CodingKey {
        case teamID, teamName, teamURL, userID, clientID, connectedAt
    }

    // A file edited by hand can't widen anything: the ids have to be Slack's, a team URL that
    // isn't Slack's is dropped, and so is a client ID that isn't one, or that's Bifrost's own,
    // which would otherwise read at the user's own app's limits on Bifrost's shared app.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let teamID = try container.decode(String.self, forKey: .teamID)
        let userID = try container.decode(String.self, forKey: .userID)
        guard SlackIDs.isTeam(teamID), SlackIDs.isUser(userID) else {
            throw DecodingError.dataCorruptedError(
                forKey: .teamID, in: container, debugDescription: "Not a Slack team and user.")
        }
        let clientID = try container.decodeIfPresent(String.self, forKey: .clientID)
        self.init(
            teamID: teamID, teamName: try container.decode(String.self, forKey: .teamName),
            teamURL: try container.decode(String.self, forKey: .teamURL), userID: userID,
            clientID: clientID.flatMap(SlackApp.own).flatMap { $0.isOwn ? $0.clientID : nil },
            connectedAt: Date(
                milliseconds: try container.decode(Int64.self, forKey: .connectedAt)))
    }

    // Every key is written, a missing client ID as null, as stores.md describes the file.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(teamID, forKey: .teamID)
        try container.encode(teamName, forKey: .teamName)
        try container.encode(teamURL, forKey: .teamURL)
        try container.encode(userID, forKey: .userID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(connectedAt.milliseconds, forKey: .connectedAt)
    }

    // The team URL in the one form Bifrost builds links on, https://<name>.slack.com/, or nil for
    // anything else: another scheme or host, a port, a user, a query or a path. The host has to
    // be a name LinkHost takes as well, as the link rule checks it again.
    package static func teamURL(_ text: String) -> String? {
        let suffix = ".slack.com"
        guard let parts = URLComponents(string: text), parts.scheme == "https",
            let host = parts.host, host.hasSuffix(suffix), LinkHost.isName(host),
            parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil,
            parts.fragment == nil, parts.path.isEmpty || parts.path == "/"
        else { return nil }
        let labels = host.dropLast(suffix.count)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty,
            labels.allSatisfy({ $0.wholeMatch(of: /[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?/) != nil })
        else { return nil }
        return "https://\(host)/"
    }
}

// What a sign-in's code swaps for. The user's tokens sit under authed_user and their expiry is
// that token's own expires_in. A token at the top level would be a bot token, which Bifrost never
// asks for, so it's kept only to be revoked.
package struct SlackGrant: Sendable, Redacted {
    package let tokens: SlackTokens
    package let teamID: String
    package let teamName: String
    package let userID: String
    // authed_user's scopes, in Slack's order.
    package let scopes: [String]
    package let tokenType: String
    // Tokens at the top level of the answer, a refresh token first.
    package let botTokens: [String]

    package var redactedName: String { "SlackGrant" }

    // Every token the grant holds, in the order Bifrost revokes them: refresh tokens first, as
    // they're the ones that live for up to 30 days.
    package var allTokens: [String] { [tokens.refresh, tokens.access] + botTokens }

    // nil when the grant is exactly what Bifrost asked for: a user token with the three scopes and
    // no bot token. Anything else is more access than Bifrost wants, so it's revoked.
    package var problem: SignInProblem? {
        let asked = SlackApp.userScopes
        guard botTokens.isEmpty, tokenType == "user", scopes.count == asked.count,
            Set(scopes) == Set(asked)
        else { return .unexpectedScopes }
        return nil
    }

    package static func parse(_ data: Data, now: Date) -> Result<SlackGrant, SlackProblem> {
        guard let answer = SlackAnswers.decode(GrantAnswer.self, data) else {
            return .failure(.badAnswer)
        }
        guard answer.ok else { return .failure(.slack(SlackCode.clean(answer.error ?? ""))) }
        guard let user = answer.authedUser, let access = user.accessToken,
            SlackAnswers.isToken(access)
        else { return .failure(.badAnswer) }
        guard let refresh = user.refreshToken else { return .failure(.noRotation) }
        guard SlackAnswers.isToken(refresh),
            let expiresAt = SlackAnswers.expiry(user.expiresIn, now: now),
            let teamID = answer.team?.id, SlackIDs.isTeam(teamID),
            let teamName = answer.team?.name, let userID = user.id, SlackIDs.isUser(userID)
        else { return .failure(.badAnswer) }
        let bot = [answer.refreshToken, answer.accessToken].compactMap { $0 }
            .filter { !$0.isEmpty }
        return .success(
            SlackGrant(
                tokens: SlackTokens(access: access, refresh: refresh, expiresAt: expiresAt),
                teamID: teamID, teamName: teamName, userID: userID,
                scopes: SlackAnswers.scopes(user.scope ?? ""), tokenType: user.tokenType ?? "",
                botTokens: bot))
    }
}

// The parts of Slack's answers Bifrost reads, with Slack's snake_case keys. Both hold tokens, so
// neither shows its fields.
private struct GrantAnswer: Decodable, Redacted {
    struct Team: Decodable {
        let id: String?
        let name: String?
    }

    struct User: Decodable {
        let id: String?
        let scope: String?
        let accessToken: String?
        let tokenType: String?
        let refreshToken: String?
        let expiresIn: Int?
    }

    let ok: Bool
    let error: String?
    let accessToken: String?
    let refreshToken: String?
    let team: Team?
    let authedUser: User?

    var redactedName: String { "GrantAnswer" }
}

private struct RefreshAnswer: Decodable, Redacted {
    let ok: Bool
    let error: String?
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int?
    let tokenType: String?
    let scope: String?

    var redactedName: String { "RefreshAnswer" }
}

enum SlackAnswers {
    static func decode<Answer: Decodable>(_ type: Answer.Type, _ data: Data) -> Answer? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }

    // A token goes in a header, so it has to be one line of the characters Slack's tokens use.
    static func isToken(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9._\-]{1,1024}/) != nil
    }

    // When a token with this many seconds left runs out, for a count from 1 s to a year.
    static func expiry(_ seconds: Int?, now: Date) -> Date? {
        guard let seconds, (1...31_536_000).contains(seconds) else { return nil }
        return now.addingTimeInterval(TimeInterval(seconds))
    }

    static func scopes(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // Every token in an answer Slack said was fine, in the order Bifrost revokes them, refresh
    // tokens first: the user's under authed_user and any at the top level. It's read loosely, so
    // an answer that's ok but not in a shape Bifrost takes still gives up its tokens to be
    // revoked. Anything else gives none.
    static func tokens(in data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["ok"] as? Bool == true
        else { return [] }
        let user = object["authed_user"] as? [String: Any] ?? [:]
        let found = [
            user["refresh_token"], object["refresh_token"], user["access_token"],
            object["access_token"],
        ]
        return found.compactMap { $0 as? String }.filter(isToken)
            .reduce(into: [String]()) { list, token in
                if !list.contains(token) { list.append(token) }
            }
    }
}

extension Date {
    // Whole milliseconds since 1970, the form Heimdall's files keep times in.
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded(.down)) }

    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
