import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Slack's PKCE sign-in as values: the verifier and challenge, the authorize URL, and which
// callbacks count.

private func signIn(_ variant: AppVariant = .development) -> SlackSignIn {
    SlackSignIn(app: .bifrost, redirect: SlackRedirect.uri(for: variant), startedAt: .zero)
}

// The URL Slack sends the browser back to, with these query parameters.
private func callback(_ query: String, base: String = "bifrost-dev://slack-auth") -> URL {
    URL(string: "\(base)?\(query)") ?? URL(filePath: "/")
}

private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

@Suite("Slack sign-in")
struct SlackSignInTests {
    // Slack's own example of PKCE.
    @Test func theChallengeIsS256OfTheVerifier() {
        expectEqual(
            PKCE.challenge(for: "secretpassword"), "ldMBaaWcQYtSATMV_IG8mf3wp7A6EW80arYoSW80ntU")
        let pkce = PKCE.make()
        expectEqual(pkce.challenge, PKCE.challenge(for: pkce.verifier))
    }

    @Test func theVerifierIsLongAndURLSafe() {
        for _ in 0..<20 {
            let verifier = PKCE.make().verifier
            #expect((43...128).contains(verifier.count))
            expectEqual(verifier.count, 86)
            #expect(verifier.wholeMatch(of: /[A-Za-z0-9\-._~]+/) != nil)
        }
    }

    @Test func twoSignInsHaveDifferentStates() {
        let first = signIn()
        let second = signIn()
        #expect(first.state != second.state)
        #expect(first.pkce.verifier != second.pkce.verifier)
        expectEqual(first.state.count, 43)
    }

    @Test(arguments: [AppVariant.development, .release])
    func theAuthorizeURLAsksForTheThreeUserScopesAndNoBotScope(variant: AppVariant) throws {
        let sign = signIn(variant)
        let url = sign.authorizeURL
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        expectEqual(parts.scheme, "https")
        expectEqual(parts.host, "slack.com")
        expectEqual(parts.path, "/oauth/v2/authorize")
        let items = parts.queryItems ?? []
        expectEqual(
            items.map(\.name),
            [
                "client_id", "user_scope", "redirect_uri", "state", "code_challenge",
                "code_challenge_method",
            ])
        // No scope parameter at all, empty or not, as that's where a bot scope would go.
        #expect(!items.contains { $0.name == "scope" })
        let values = query(url)
        expectEqual(values["client_id"], "12849962029716.12874651354464")
        expectEqual(values["user_scope"], "channels:history,channels:read,users:read")
        expectEqual(values["code_challenge_method"], "S256")
        expectEqual(values["code_challenge"], sign.pkce.challenge)
        expectEqual(values["state"], sign.state)
        let redirect = variant == .release ? "bifrost://slack-auth" : "bifrost-dev://slack-auth"
        expectEqual(values["redirect_uri"], redirect)
        // A colon, a comma and a slash go over percent-encoded, and the verifier never goes.
        let raw = parts.percentEncodedQuery ?? ""
        #expect(raw.contains("user_scope=channels%3Ahistory%2Cchannels%3Aread%2Cusers%3Aread"))
        #expect(raw.contains("redirect_uri=bifrost"))
        #expect(raw.contains("%3A%2F%2Fslack-auth"))
        #expect(!url.absoluteString.contains(sign.pkce.verifier))
    }

    // The user's own app is taken only from a client ID Slack would give: two numbers of 1 to 20
    // ASCII digits with a dot between them, with nothing round them, and a digit with a mark on it
    // or from another script isn't one. Bifrost's own ID gives Bifrost's app, not an own one, and
    // an own app's sign-in asks for its own client ID.
    @Test func anOwnClientIDMustBeTwoNumbers() throws {
        let twenty = String(repeating: "9", count: 20)
        for good in ["1.2", "1234567890.9876543210", "\(twenty).\(twenty)", "01.00"] {
            let app = try #require(SlackApp.own(good), "\(good)")
            expectEqual(app.clientID, good, "\(good)")
            #expect(app.isOwn, "\(good)")
        }
        let bad = [
            "", "1", "12", "1.", ".1", ".", "1.2.3", "1..2", " 1.2", "1.2 ", "1.2\n", "\n1.2",
            "1,2", "-1.2", "+1.2", "1.-2", "1e3.2", "a.b", "0x1.2", "1.2a", "9\(twenty).1",
            "1.9\(twenty)", "\u{0661}.\u{0662}", "\u{FF11}.\u{FF12}", "1\u{FF0E}2", "1\u{0301}.2",
            "1.2\u{0301}", "1.2\u{200B}", "\u{200E}1.2", "1\u{2024}2",
        ]
        for text in bad {
            #expect(SlackApp.own(text) == nil, "\(text.unicodeScalars.map(\.value))")
        }
        expectEqual(SlackApp.own(SlackApp.bifrost.clientID), .bifrost)
        expectEqual(SlackApp.bifrost.isOwn, false)

        let own = try #require(SlackApp.own("1234567890.9876543210"))
        let sign = SlackSignIn(
            app: own, redirect: SlackRedirect.uri(for: .development), startedAt: .zero)
        expectEqual(query(sign.authorizeURL)["client_id"], "1234567890.9876543210")
    }

    @Test func theRightCallbackGivesItsCode() {
        let sign = signIn()
        let url = callback("code=test-code-1&state=\(sign.state)")
        expectEqual(sign.callback(url), .code("test-code-1"))
        // A browser can add a lone / as the path when it hands the link over.
        let slash = callback(
            "code=test-code-1&state=\(sign.state)", base: "bifrost-dev://slack-auth/")
        expectEqual(sign.callback(slash), .code("test-code-1"))
    }

    @Test func aCallbackWithAnotherStateIsIgnored() {
        let sign = signIn()
        let other = signIn()
        for text in [
            "code=test-code-1&state=\(other.state)", "code=test-code-1",
            "code=test-code-1&state=", "code=test-code-1&state=\(sign.state)&state=\(other.state)",
        ] {
            #expect(sign.callback(callback(text)) == nil, "\(text)")
        }
    }

    // Another scheme, host or path, a port, a user, a code given twice and a code that can't be
    // one are each not this sign-in's callback.
    @Test func aCallbackThatIsntOursIsIgnored() {
        let sign = signIn()
        let state = "state=\(sign.state)"
        let urls = [
            callback("code=c&\(state)", base: "bifrost://slack-auth"),
            callback("code=c&\(state)", base: "https://slack-auth"),
            callback("code=c&\(state)", base: "bifrost-dev://other"),
            callback("code=c&\(state)", base: "bifrost-dev://slack-auth/more"),
            callback("code=c&\(state)", base: "bifrost-dev://slack-auth:8080"),
            callback("code=c&\(state)", base: "bifrost-dev://someone@slack-auth"),
            callback("code=c&code=d&\(state)"),
            callback("code=a%20b&\(state)"),
            callback(state),
        ]
        for url in urls {
            #expect(sign.callback(url) == nil, "\(url)")
        }
    }

    @Test func anErrorCallbackIsDenied() {
        let sign = signIn()
        let state = "state=\(sign.state)"
        expectEqual(sign.callback(callback("error=access_denied&\(state)")), .refused(.denied))
        expectEqual(
            sign.callback(callback("error=invalid_scope&\(state)")),
            .refused(.slack("invalid_scope")))
        // A code that isn't one of Slack's never reaches the Event log or Settings as it is.
        expectEqual(
            sign.callback(callback("error=Click%20here%20now&\(state)")),
            .refused(.slack("unknown")))
        // An error with another state is still ignored.
        #expect(sign.callback(callback("error=access_denied&state=other")) == nil)
    }

    @Test func aSignInWaitsTenMinutes() {
        let sign = SlackSignIn(
            app: .bifrost, redirect: SlackRedirect.uri(for: .development),
            startedAt: .seconds(30))
        #expect(sign.isWaiting(at: .seconds(629)))
        #expect(!sign.isWaiting(at: .seconds(630)))
    }

    // The verifier, the state and the code stay out of every printout.
    @Test func aSignInNeverShowsItsSecrets() {
        let sign = signIn()
        let code = SignInCallback.code("test-code-1")
        var dumped = ""
        dump(sign, to: &dumped)
        dump(code, to: &dumped)
        let texts = [
            String(describing: sign), String(reflecting: sign), String(describing: sign.pkce),
            String(reflecting: sign.pkce), "\(code)", String(reflecting: code), dumped,
        ]
        for text in texts {
            #expect(!text.contains(sign.state))
            #expect(!text.contains(sign.pkce.verifier))
            #expect(!text.contains("test-code-1"))
        }
        expectEqual("\(sign)", "SlackSignIn(***)")
        expectEqual("\(code)", "code(***)")
        expectEqual("\(SignInCallback.refused(.denied))", "refused(denied)")
    }
}
