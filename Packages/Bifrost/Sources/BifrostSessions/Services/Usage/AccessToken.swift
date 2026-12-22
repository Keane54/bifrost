import BifrostFoundation
import Foundation

// Reads the access token of the Claude Code login from the macOS Keychain
// (docs/behaviour/usage.md, "The account values"). SECURITY: the read never logs, stores or
// returns the Keychain text. It gives the access token only to its caller, in memory. It uses
// only the access token and never keeps the refresh token. A test gives a fake runner, so no
// test reads the Keychain.
package enum AccessToken {
    package static let securityPath = "/usr/bin/security"
    // The Keychain item of the Claude Code login.
    package static let keychainService = "Claude Code-credentials"
    // Fixed arguments. -w prints the secret text, and the read keeps it in memory only.
    package static let arguments = ["find-generic-password", "-s", keychainService, "-w"]
    // macOS can ask the user to allow the read, and security waits for the answer, so the limit
    // leaves a person time to give one. A read with no question ends at once.
    package static let timeout = Duration.seconds(120)
    // How security ends when the user refuses the read: the low byte of errSecAuthFailed (-25293),
    // or of errSecUserCanceled (-128).
    static let refusedCodes: Set<Int32> = [51, 128]
    // A token that ends within this time could expire during the request, so it counts as
    // expired.
    package static let expiryMargin = Duration.seconds(60)

    // What a read gave.
    package enum Answer: Sendable, Equatable {
        case token(String)
        // A failed command (exit 44 with no login in the Keychain), bad JSON, a missing field, or
        // a token that has expired.
        case noToken
        // The user refused the read, or nobody answered the question within the time limit.
        case notAllowed
    }

    // The read never throws and logs nothing, so no error text can hold the Keychain data.
    // now gives the time after the read, because a token can expire while the question of macOS
    // waits for its answer.
    package static func read(
        _ runner: any CommandRunner, now: @Sendable () -> Date
    ) async -> Answer {
        let result = await runner.run(securityPath, arguments, timeout: timeout)
        if result.succeeded {
            return token(in: result.stdout, now: now()).map(Answer.token) ?? .noToken
        }
        switch result.end {
        case .timedOut: return .notAllowed
        case .exited(let code) where refusedCodes.contains(code): return .notAllowed
        default: return .noToken
        }
    }

    // The access token in the JSON of the login, or nil.
    private static func token(in text: String, now: Date) -> String? {
        guard
            let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
            let login = json.object?["claudeAiOauth"]?.object,
            let token = login["accessToken"]?.string, !token.isEmpty,
            // A token with no expiry time is another shape.
            let expiresAt = login["expiresAt"]?.finiteNumber
        else { return nil }
        // The expiry time is in milliseconds since 1970. The compare uses Double, so a far time
        // cannot overflow.
        let nowMs = now.timeIntervalSince1970 * 1000
        guard expiresAt > nowMs + expiryMargin / .milliseconds(1) else { return nil }
        return token
    }
}
