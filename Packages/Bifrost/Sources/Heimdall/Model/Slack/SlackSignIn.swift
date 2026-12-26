import BifrostFoundation
import CryptoKit
import Foundation

// Slack's sign-in is OAuth with PKCE and no client secret: Bifrost opens Slack's authorize page
// in the browser with a challenge, Slack sends the browser back to Bifrost's own URL scheme with
// a code, and Bifrost swaps the code for tokens with the verifier only it knows. A state value
// ties the callback to the sign-in that asked for it, so a link some web page opens can't sign
// Bifrost in to another workspace.
//
// The verifier, the state and the code are secrets until the sign-in ends, so none of these types
// shows them in a description, a debug description or a mirror, and a failed test or a crash log
// prints *** instead.

// The verifier and its challenge. The verifier is 64 random bytes as unpadded base64url (86
// characters) and the challenge is the unpadded base64url of its SHA-256, which Slack's own
// example pins: "secretpassword" gives ldMBaaWcQYtSATMV_IG8mf3wp7A6EW80arYoSW80ntU.
package struct PKCE: Sendable, Equatable, Redacted {
    package let verifier: String
    package let challenge: String

    package static func make() -> PKCE {
        let verifier = SignInRandom.text(bytes: 64)
        return PKCE(verifier: verifier, challenge: challenge(for: verifier))
    }

    package static func challenge(for verifier: String) -> String {
        SignInRandom.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    package var redactedName: String { "PKCE" }
}

// One sign-in, from the moment Bifrost opens the authorize page until the callback comes or the
// wait ends. startedAt is when it started on the account's clock, so a callback after the wait
// is turned away even if the timer hasn't fired yet.
package struct SlackSignIn: Sendable, Equatable, Redacted {
    // How long a sign-in waits for its callback.
    package static let wait = Duration.seconds(600)

    package let app: SlackApp
    package let redirect: String
    package let state: String
    package let pkce: PKCE
    package let startedAt: Duration

    package init(app: SlackApp, redirect: String, startedAt: Duration) {
        self.app = app
        self.redirect = redirect
        self.startedAt = startedAt
        state = SignInRandom.text(bytes: 32)
        pkce = PKCE.make()
    }

    // Slack's authorize page, asking for the three user scopes and nothing else. There's no
    // scope parameter at all, as that's where a bot scope would go and Bifrost has none, and
    // every value is percent-encoded down to RFC 3986's unreserved characters.
    package var authorizeURL: URL {
        let items = [
            ("client_id", app.clientID),
            ("user_scope", SlackApp.userScopes.joined(separator: ",")),
            ("redirect_uri", redirect),
            ("state", state),
            ("code_challenge", pkce.challenge),
            ("code_challenge_method", "S256"),
        ]
        return URL(string: "https://slack.com/oauth/v2/authorize?\(FormText.encode(items))")
            ?? URL(filePath: "/")
    }

    // Whether the sign-in still waits at this point on the account's clock.
    package func isWaiting(at now: Duration) -> Bool { now - startedAt < Self.wait }

    // What a URL at Bifrost's scheme says about this sign-in, or nil when it isn't this
    // sign-in's callback: another scheme, host or path, a port or a user, no state, a state that
    // isn't this one's, a parameter given twice, or a code that can't be one. A browser can hand
    // the callback over with a lone / as its path, so that counts as no path.
    package func callback(_ url: URL) -> SignInCallback? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let ours = URLComponents(string: redirect),
            parts.scheme?.lowercased() == ours.scheme?.lowercased(),
            parts.host?.lowercased() == ours.host?.lowercased(),
            parts.path.isEmpty || parts.path == "/",
            parts.port == nil, parts.user == nil, parts.password == nil
        else { return nil }
        let items = parts.queryItems ?? []
        let names = items.map(\.name)
        guard Set(names).count == names.count else { return nil }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard values["state"] == state else { return nil }
        if let error = values["error"] {
            return .refused(error == "access_denied" ? .denied : .slack(SlackCode.clean(error)))
        }
        guard let code = values["code"], code.wholeMatch(of: /[A-Za-z0-9._\-]{1,512}/) != nil
        else { return nil }
        return .code(code)
    }

    package var redactedName: String { "SlackSignIn" }
}

// What a callback brought: a code to swap for tokens, or why Slack didn't sign Bifrost in.
package enum SignInCallback: Equatable, Sendable, Redacted {
    case code(String)
    case refused(SignInProblem)

    package var redactedName: String { "SignInCallback" }

    // A refusal holds no secret, so it shows which one it was.
    package var description: String {
        switch self {
        case .code: "code(***)"
        case .refused(let problem): "refused(\(problem))"
        }
    }
}

// Why a sign-in ended without connecting. Each has its own text in Settings (Task 4).
package enum SignInProblem: Error, Equatable, Sendable {
    // The user didn't press Allow.
    case denied
    // No callback in 10 minutes.
    case timedOut
    // Slack couldn't be reached.
    case offline
    // Slack gave more than the three user scopes, or a bot token, so Bifrost revoked it all.
    case unexpectedScopes
    // The keychain wouldn't keep the tokens, so Bifrost revoked them.
    case keychain
    // The user's own app has token rotation off, so Bifrost revoked its token.
    case noRotation
    // Slack refused, with its error code.
    case slack(String)
}

// A value that holds a secret and so never shows its fields: its description and debug
// description are its name and ***, and its mirror is empty, so dump, String(reflecting:) and a
// failed test's printout all leave the secret out.
package protocol Redacted: CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    var redactedName: String { get }
}

extension Redacted {
    package var description: String { "\(redactedName)(***)" }
    package var debugDescription: String { description }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

// Slack's error codes are short snake_case words. Anything else becomes "unknown", so a code that
// reaches the Event log or Settings can't carry text Slack didn't mean to send.
package enum SlackCode {
    package static func clean(_ code: String) -> String {
        code.wholeMatch(of: /[a-z0-9_]{1,64}/) != nil ? code : "unknown"
    }
}

// The random values of a sign-in, from the system's random generator.
enum SignInRandom {
    static func text(bytes count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}
