import Foundation
import Testing

@testable import Heimdall

// What a sign-in's code and a refresh swap for, read from the answers the spike recorded, and
// the workspace slack.json keeps.

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Slack grants")
struct SlackGrantTests {
    @Test func theFixtureGrantParses() throws {
        let grant = try SlackGrant.parse(SlackFixtures.grant(), now: now).get()
        #expect(grant.tokens.access == SlackFixtures.access[0])
        #expect(grant.tokens.refresh == SlackFixtures.refresh[0])
        // The expiry is the token's own expires_in, not a fixed 12 hours.
        #expect(grant.tokens.expiresAt == now.addingTimeInterval(43_199))
        #expect(grant.teamID == SlackFixtures.teamID)
        #expect(grant.teamName == SlackFixtures.teamName)
        #expect(grant.userID == SlackFixtures.userID)
        #expect(grant.scopes == SlackApp.userScopes)
        #expect(grant.problem == nil)
        #expect(grant.allTokens == [SlackFixtures.refresh[0], SlackFixtures.access[0]])
    }

    // A fourth scope or a bot token is more than Bifrost asked for, and every token it came with
    // is listed for the revoke, refresh tokens first.
    @Test func aGrantWithAnotherScopeIsRefused() throws {
        let wider = SlackFixtures.grant(scope: "\(SlackFixtures.scopes),im:history")
        #expect(try SlackGrant.parse(wider, now: now).get().problem == .unexpectedScopes)
        let fewer = SlackFixtures.grant(scope: "channels:history,channels:read")
        #expect(try SlackGrant.parse(fewer, now: now).get().problem == .unexpectedScopes)
        let bot = try SlackGrant.parse(
            SlackFixtures.grant(bot: SlackFixtures.botToken), now: now
        ).get()
        #expect(bot.problem == .unexpectedScopes)
        #expect(
            bot.allTokens == [
                SlackFixtures.refresh[0], SlackFixtures.access[0], SlackFixtures.botToken,
            ])
    }

    @Test func aGrantSlackRefusedGivesItsCode() {
        let refused = SlackGrant.parse(SlackFixtures.error("invalid_code"), now: now)
        #expect(throws: SlackProblem.slack("invalid_code")) { try refused.get() }
        for text in ["", "[]", #"{"ok":true}"#, #"{"ok":true,"authed_user":{}}"#] {
            let parsed = SlackGrant.parse(Data(text.utf8), now: now)
            #expect(throws: SlackProblem.badAnswer) { try parsed.get() }
        }
        // A token that couldn't go in a header is no token.
        let broken = Data(
            String(decoding: SlackFixtures.grant(), as: UTF8.self)
                .replacing(SlackFixtures.access[0], with: "xoxe.xoxp-1-a\\nb").utf8)
        #expect(throws: SlackProblem.badAnswer) { try SlackGrant.parse(broken, now: now).get() }
    }

    @Test func tokensNeverShowInTheirDescription() throws {
        let tokens = try SlackGrant.parse(SlackFixtures.grant(), now: now).get().tokens
        #expect(tokens.description == "SlackTokens(***)")
        #expect("\(tokens)" == "SlackTokens(***)")
    }

    // R13: not in String(reflecting:), dump or an interpolated Result either, which is how a
    // failed check or a crash log would show one.
    @Test func tokensNeverShowInReflection() throws {
        let grant = try SlackGrant.parse(SlackFixtures.grant(), now: now).get()
        let result: Result<SlackTokens, SlackProblem> = .success(grant.tokens)
        var dumped = ""
        dump(grant, to: &dumped)
        dump(grant.tokens, to: &dumped)
        dump(result, to: &dumped)
        let texts = [
            String(reflecting: grant.tokens), String(reflecting: grant), "\(grant)", "\(result)",
            String(reflecting: result), dumped,
        ]
        for text in texts {
            #expect(!text.contains(SlackFixtures.access[0]))
            #expect(!text.contains(SlackFixtures.refresh[0]))
        }
        #expect(Mirror(reflecting: grant.tokens).children.isEmpty)
    }

    @Test func theRefreshFixtureParses() throws {
        let tokens = try SlackTokens.refreshed(SlackFixtures.refreshed(1), now: now).get()
        #expect(tokens.access == SlackFixtures.access[1])
        #expect(tokens.refresh == SlackFixtures.refresh[1])
        #expect(tokens.expiresAt == now.addingTimeInterval(43_200))
    }

    @Test func aRefreshWithMoreScopesOrNoTokenIsABadAnswer() {
        let wider = SlackFixtures.refreshed(1, scope: "identify,\(SlackFixtures.scopes),im:history")
        #expect(throws: SlackProblem.badAnswer) {
            try SlackTokens.refreshed(wider, now: now).get()
        }
        #expect(throws: SlackProblem.badAnswer) {
            try SlackTokens.refreshed(SlackFixtures.refreshed(1, expiresIn: 0), now: now).get()
        }
        #expect(throws: SlackProblem.badAnswer) {
            try SlackTokens.refreshed(SlackFixtures.grant(), now: now).get()
        }
        let refused = SlackTokens.refreshed(SlackFixtures.error("invalid_refresh_token"), now: now)
        #expect(throws: SlackProblem.slack("invalid_refresh_token")) { try refused.get() }
    }

    // Tokens keep their time as whole milliseconds, as every Heimdall file does.
    @Test func tokensKeepTheirExpiryInMilliseconds() throws {
        let tokens = SlackTokens(
            access: SlackFixtures.access[0], refresh: SlackFixtures.refresh[0],
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000.5))
        let data = try JSONEncoder().encode(tokens)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["expiresAt"] as? Int == 1_800_000_000_500)
        #expect(try JSONDecoder().decode(SlackTokens.self, from: data) == tokens)
    }

    // A team URL is only ever https under .slack.com, in one form, so a link to a Slack message
    // can't be pointed anywhere else, by Slack's answer or by slack.json edited by hand.
    @Test func aTeamURLThatIsntSlacksIsDropped() {
        #expect(SlackConnection.teamURL("https://example-team.slack.com/") == SlackFixtures.teamURL)
        #expect(SlackConnection.teamURL("https://example-team.slack.com") == SlackFixtures.teamURL)
        #expect(
            SlackConnection.teamURL("https://example.enterprise.slack.com/")
                == "https://example.enterprise.slack.com/")
        for bad in [
            "http://example-team.slack.com/", "https://evilslack.com/", "https://slack.com/",
            "https://x.slack.com.evil.test/", "https://example-team.slack.com:8443/",
            "https://someone@example-team.slack.com/", "https://example-team.slack.com/a",
            "https://example-team.slack.com/?a=b", "https://-team.slack.com/",
            "https://EXAMPLE.slack.com/", "https://a..slack.com/", "",
        ] {
            #expect(SlackConnection.teamURL(bad) == nil, "\(bad)")
        }
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: "example-team",
            teamURL: "https://evilslack.com/", userID: SlackFixtures.userID, clientID: nil,
            connectedAt: now)
        #expect(connection.teamURL == "")
    }

    // slack.json's connection, with every key, a missing client ID as null and the time in ms.
    @Test func aConnectionKeepsItsFileForm() throws {
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
            connectedAt: now)
        let data = try JSONEncoder().encode(connection)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["clientID"] is NSNull)
        #expect(object["connectedAt"] as? Int == 1_800_000_000_000)
        #expect(try JSONDecoder().decode(SlackConnection.self, from: data) == connection)
        // A client ID that's Bifrost's own, or isn't one, reads as none, and the user's own
        // app's is kept.
        let rows: [(String, String?)] = [
            (SlackApp.bifrost.clientID, nil), ("1.2.3", nil), ("1234.5678", "1234.5678"),
        ]
        for (clientID, kept) in rows {
            let named = SlackConnection(
                teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
                teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID,
                clientID: clientID, connectedAt: now)
            let read = try JSONDecoder().decode(
                SlackConnection.self, from: try JSONEncoder().encode(named))
            #expect(read.clientID == kept, "\(clientID)")
        }
        // A connection edited to ids that aren't Slack's doesn't open.
        let text = String(decoding: data, as: UTF8.self)
        let edited = Data(text.replacing(SlackFixtures.teamID, with: "D0EXAMPLE1").utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(SlackConnection.self, from: edited)
        }
    }

    @Test func idsHaveSlacksShapes() {
        #expect(SlackIDs.isChannel("C0EXAMPLE1"))
        #expect(!SlackIDs.isChannel("D0EXAMPLE1") && !SlackIDs.isChannel("G0EXAMPLE1"))
        #expect(!SlackIDs.isChannel("C0EX") && !SlackIDs.isChannel("c0example1"))
        #expect(SlackIDs.isUser("U0EXAMPLE1") && SlackIDs.isUser("W0EXAMPLE1"))
        #expect(!SlackIDs.isUser("B0EXAMPLE1"))
        #expect(SlackIDs.isTeam("T0EXAMPLE1") && !SlackIDs.isTeam("E0EXAMPLE1"))
        // An id can be up to 31 characters, so there's room for Slack's to get longer.
        let longest = String(repeating: "A", count: 30)
        #expect(SlackIDs.isChannel("C\(longest)") && !SlackIDs.isChannel("C\(longest)A"))
        #expect(SlackIDs.isUser("U\(longest)") && !SlackIDs.isUser("U\(longest)A"))
        #expect(SlackIDs.isTeam("T\(longest)") && !SlackIDs.isTeam("T\(longest)A"))
        #expect(!SlackIDs.isChannel("G\(longest)") && !SlackIDs.isChannel("D\(longest)"))
        #expect(SlackIDs.isTimestamp("1800000000.123456"))
        #expect(!SlackIDs.isTimestamp("1800000000.12345") && !SlackIDs.isTimestamp("x"))
    }

    // An answer Slack said was fine gives every token in it for the revoke, refresh tokens first,
    // even when it isn't in a shape Bifrost takes. One Slack refused, or that isn't JSON, gives
    // none.
    @Test func anOkAnswerGivesItsTokensToRevoke() {
        let full = SlackFixtures.grant(bot: SlackFixtures.botToken)
        #expect(
            SlackAnswers.tokens(in: full)
                == [SlackFixtures.refresh[0], SlackFixtures.access[0], SlackFixtures.botToken])
        #expect(
            SlackAnswers.tokens(in: SlackFixtures.refreshed(1))
                == [SlackFixtures.refresh[1], SlackFixtures.access[1]])
        let odd = Data(
            #"{"ok":true,"team":null,"authed_user":{"access_token":"x y","refresh_token":7}}"#.utf8)
        #expect(SlackAnswers.tokens(in: odd).isEmpty)
        #expect(SlackAnswers.tokens(in: SlackFixtures.error("invalid_code")).isEmpty)
        #expect(SlackAnswers.tokens(in: Data("not json".utf8)).isEmpty)
    }
}
